//! Stateful on-demand sampler that reads only the metrics requested by active visible widgets.
//! No background thread and no data persistence: callers invoke `sample` while the panel is open
//! and `reset` when closing or pausing so rate metrics never average across idle gaps.

use crate::calc::{
    BatteryBasic, BatteryDetails, CpuTimes, NetCounters, ProcessKey, ProcessSample, aggregate_apps, combine_battery,
    cpu_busy_percent,
};
use crate::model::{App, Disk, Memory, SystemRequest, SystemSnapshot};
use std::collections::HashMap;
use std::time::{Duration, Instant};

/// Battery health and cycle count change slowly; cache them for 5 minutes like macOS `SystemStats`.
const BATTERY_DETAILS_TTL: Duration = Duration::from_secs(300);
/// Disk space changes slowly; avoid querying the volume every 2 seconds while the panel is open.
const DISK_TTL: Duration = Duration::from_secs(10);
/// Enumerating all running processes is the heaviest live call; throttle to 4 s after the initial pair.
const APPS_TTL: Duration = Duration::from_secs(4);

/// Platform probe abstraction so unit tests can inject deterministic synthetic counters.
pub trait SystemProbe: Send {
    fn cpu_times(&mut self) -> Option<CpuTimes>;
    fn memory(&mut self) -> Option<Memory>;
    fn disk(&mut self) -> Option<Disk>;
    fn network_counters(&mut self) -> Option<NetCounters>;
    fn battery_basic(&mut self) -> Option<BatteryBasic>;
    fn battery_details(&mut self) -> BatteryDetails;
    fn processes(&mut self) -> Option<Vec<ProcessSample>>;
    fn logical_cores(&self) -> usize {
        std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1)
    }
}

/// Non-Windows fallback probe: reports every reading as unavailable rather than fabricating data.
#[cfg(not(windows))]
#[derive(Default)]
pub struct PlatformProbe;

#[cfg(not(windows))]
impl SystemProbe for PlatformProbe {
    fn cpu_times(&mut self) -> Option<CpuTimes> {
        None
    }
    fn memory(&mut self) -> Option<Memory> {
        None
    }
    fn disk(&mut self) -> Option<Disk> {
        None
    }
    fn network_counters(&mut self) -> Option<NetCounters> {
        None
    }
    fn battery_basic(&mut self) -> Option<BatteryBasic> {
        None
    }
    fn battery_details(&mut self) -> BatteryDetails {
        BatteryDetails::default()
    }
    fn processes(&mut self) -> Option<Vec<ProcessSample>> {
        None
    }
}

#[cfg(windows)]
pub use crate::win32::Win32Probe as PlatformProbe;

pub struct SystemSampler<P: SystemProbe = PlatformProbe> {
    probe: P,
    last_cpu: Option<CpuTimes>,
    last_net: Option<(NetCounters, Instant)>,
    last_app_times: HashMap<ProcessKey, u64>,
    last_apps_at: Option<Instant>,
    last_apps: Vec<App>,
    apps_samples: u32,
    disk_cache: Option<(Disk, Instant)>,
    battery_details_cache: Option<(BatteryDetails, Instant)>,
}

impl Default for SystemSampler<PlatformProbe> {
    fn default() -> Self {
        Self::new()
    }
}

impl SystemSampler<PlatformProbe> {
    pub fn new() -> Self {
        Self::with_probe(PlatformProbe)
    }
}

impl<P: SystemProbe> SystemSampler<P> {
    pub fn with_probe(probe: P) -> Self {
        Self {
            probe,
            last_cpu: None,
            last_net: None,
            last_app_times: HashMap::new(),
            last_apps_at: None,
            last_apps: Vec::new(),
            apps_samples: 0,
            disk_cache: None,
            battery_details_cache: None,
        }
    }

    /// Forgets previous rate counters so a reading after a pause is never averaged across it.
    pub fn reset(&mut self) {
        self.last_cpu = None;
        self.last_net = None;
        self.last_app_times.clear();
        self.last_apps_at = None;
        self.last_apps.clear();
        self.apps_samples = 0;
        self.disk_cache = None;
    }

    /// Samples only the metrics requested in `request`.
    pub fn sample(&mut self, request: SystemRequest) -> SystemSnapshot {
        self.sample_at(request, Instant::now())
    }

    /// Deterministic variant of `sample` accepting an explicit monotonic timestamp.
    pub fn sample_at(&mut self, request: SystemRequest, now: Instant) -> SystemSnapshot {
        let mut snap = SystemSnapshot::default();
        if request.is_empty() {
            self.reset();
            return snap;
        }

        if request.cpu {
            if let Some(curr) = self.probe.cpu_times() {
                snap.cpu = self.last_cpu.and_then(|prev| cpu_busy_percent(prev, curr));
                self.last_cpu = Some(curr);
            } else {
                self.last_cpu = None;
            }
        } else {
            self.last_cpu = None;
        }

        if request.memory {
            snap.memory = self.probe.memory();
        }

        if request.disk {
            let needs_refresh =
                self.disk_cache.is_none_or(|(_, at)| now.saturating_duration_since(at) >= DISK_TTL);
            if needs_refresh {
                snap.disk = self.probe.disk();
                self.disk_cache = snap.disk.map(|d| (d, now));
            } else {
                snap.disk = self.disk_cache.map(|(d, _)| d);
            }
        }

        if request.network {
            if let Some(curr) = self.probe.network_counters() {
                snap.network = self.last_net.and_then(|(prev, at)| {
                    now.checked_duration_since(at).and_then(|elapsed| crate::calc::network_rate(prev, curr, elapsed))
                });
                self.last_net = Some((curr, now));
            } else {
                self.last_net = None;
            }
        } else {
            self.last_net = None;
        }

        if request.battery {
            if let Some(basic) = self.probe.battery_basic() {
                let needs_refresh = self
                    .battery_details_cache
                    .is_none_or(|(_, at)| now.saturating_duration_since(at) >= BATTERY_DETAILS_TTL);
                let details = if needs_refresh {
                    let fresh = self.probe.battery_details();
                    self.battery_details_cache = Some((fresh, now));
                    fresh
                } else {
                    self.battery_details_cache.map(|(d, _)| d).unwrap_or_default()
                };
                snap.battery = Some(combine_battery(basic, details));
            } else {
                self.battery_details_cache = None;
            }
        }

        let top_apps = request.clamped_apps();
        if top_apps > 0 {
            let should_probe = self.apps_samples < 2
                || self.last_apps_at.is_none_or(|at| now.saturating_duration_since(at) >= APPS_TTL);
            if should_probe {
                if let Some(processes) = self.probe.processes() {
                    let elapsed = self.last_apps_at.and_then(|at| now.checked_duration_since(at));
                    let cores = self.probe.logical_cores();
                    let (apps, next_times) = aggregate_apps(&processes, &self.last_app_times, elapsed, cores, top_apps);
                    snap.apps = apps.clone();
                    self.last_apps = apps;
                    self.last_app_times = next_times;
                    self.last_apps_at = Some(now);
                    self.apps_samples = self.apps_samples.saturating_add(1);
                } else {
                    self.last_app_times.clear();
                    self.last_apps_at = None;
                    self.last_apps.clear();
                    self.apps_samples = 0;
                }
            } else {
                snap.apps = self.last_apps.clone();
            }
        } else {
            self.last_app_times.clear();
            self.last_apps_at = None;
            self.last_apps.clear();
            self.apps_samples = 0;
        }

        snap
    }
}
