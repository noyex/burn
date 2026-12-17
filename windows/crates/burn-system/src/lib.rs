//! Burn's live system readings for Windows: CPU, memory, disk, network throughput, battery
//! (where present) and busiest apps (executable names only, never command lines).

pub mod calc;
pub mod model;
pub mod sampler;
#[cfg(windows)]
mod win32;

pub use model::{App, Battery, Disk, Memory, Network, SystemRequest, SystemSnapshot};
pub use sampler::{PlatformProbe, SystemProbe, SystemSampler};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::calc::{
        BatteryBasic, BatteryDetails, CpuTimes, NetCounters, ProcessSample, battery_health_percent, cpu_busy_percent,
        disk_reading, memory_reading, network_rate, normalize_exe_name, parse_power_status,
    };
    use std::collections::VecDeque;
    use std::time::{Duration, Instant};

    #[derive(Default)]
    struct SyntheticProbe {
        cpu: VecDeque<Option<CpuTimes>>,
        memory: VecDeque<Option<Memory>>,
        disk: VecDeque<Option<Disk>>,
        net: VecDeque<Option<NetCounters>>,
        battery_basic: VecDeque<Option<BatteryBasic>>,
        battery_details: VecDeque<BatteryDetails>,
        processes: VecDeque<Option<Vec<ProcessSample>>>,
        cores: usize,
        calls: ProbeCalls,
    }

    #[derive(Default, Debug, PartialEq, Eq)]
    struct ProbeCalls {
        cpu: usize,
        memory: usize,
        disk: usize,
        network: usize,
        battery_basic: usize,
        battery_details: usize,
        processes: usize,
    }

    impl SystemProbe for SyntheticProbe {
        fn cpu_times(&mut self) -> Option<CpuTimes> {
            self.calls.cpu += 1;
            self.cpu.pop_front().flatten()
        }
        fn memory(&mut self) -> Option<Memory> {
            self.calls.memory += 1;
            self.memory.pop_front().flatten()
        }
        fn disk(&mut self) -> Option<Disk> {
            self.calls.disk += 1;
            self.disk.pop_front().flatten()
        }
        fn network_counters(&mut self) -> Option<NetCounters> {
            self.calls.network += 1;
            self.net.pop_front().flatten()
        }
        fn battery_basic(&mut self) -> Option<BatteryBasic> {
            self.calls.battery_basic += 1;
            self.battery_basic.pop_front().flatten()
        }
        fn battery_details(&mut self) -> BatteryDetails {
            self.calls.battery_details += 1;
            self.battery_details.pop_front().unwrap_or_default()
        }
        fn processes(&mut self) -> Option<Vec<ProcessSample>> {
            self.calls.processes += 1;
            self.processes.pop_front().flatten()
        }
        fn logical_cores(&self) -> usize {
            self.cores.max(1)
        }
    }

    #[test]
    fn cpu_percent_accounts_for_idle_inside_kernel() {
        let a = CpuTimes { idle: 1_000, kernel: 1_500, user: 500 };
        // +600 idle, +800 kernel (so 200 non-idle kernel), +200 user => total 1000, busy 400 => 40%.
        let b = CpuTimes { idle: 1_600, kernel: 2_300, user: 700 };
        let pct = cpu_busy_percent(a, b).unwrap();
        assert!((pct - 40.0).abs() < 1e-6);

        // Zero delta or counter regression yields None.
        assert_eq!(cpu_busy_percent(b, b), None);
        assert_eq!(cpu_busy_percent(b, a), None);
    }

    #[test]
    fn memory_and_disk_reject_zero_totals_and_clamp_available() {
        assert_eq!(memory_reading(0, 0), None);
        assert_eq!(memory_reading(16_000, 6_000), Some(Memory { used: 10_000, total: 16_000 }));
        assert_eq!(memory_reading(16_000, 20_000), Some(Memory { used: 0, total: 16_000 }));

        assert_eq!(disk_reading(0, 100), None);
        assert_eq!(disk_reading(500_000, 120_000), Some(Disk { total: 500_000, free: 120_000 }));
        assert_eq!(disk_reading(500_000, 999_999), Some(Disk { total: 500_000, free: 500_000 }));
    }

    #[test]
    fn network_rate_handles_normal_flow_and_counter_reset() {
        let t0 = NetCounters { down: 1_000_000, up: 500_000 };
        let t1 = NetCounters { down: 3_000_000, up: 1_000_000 };
        let rate = network_rate(t0, t1, Duration::from_secs(2)).unwrap();
        assert!((rate.down - 1_000_000.0).abs() < 1e-6);
        assert!((rate.up - 250_000.0).abs() < 1e-6);

        // Counter reset (adapter reconnected) saturates to 0 instead of underflow.
        let reset = network_rate(t1, NetCounters { down: 100, up: 1_200_000 }, Duration::from_secs(2)).unwrap();
        assert_eq!(reset.down, 0.0);
        assert!((reset.up - 100_000.0).abs() < 1e-6);

        // Zero elapsed time cannot compute a rate.
        assert_eq!(network_rate(t0, t1, Duration::ZERO), None);
    }

    #[test]
    fn battery_parsing_handles_desktop_laptop_charging_and_health() {
        // Desktop without battery (flag 128).
        assert_eq!(parse_power_status(1, 128, 255, u32::MAX), None);
        // Unknown status (flag 255).
        assert_eq!(parse_power_status(255, 255, 255, u32::MAX), None);

        // On battery with 2h 5m left (7500s).
        assert_eq!(
            parse_power_status(0, 1, 68, 7500),
            Some(BatteryBasic { percent: 68, charging: false, plugged_in: false, minutes: Some(125) })
        );

        // Plugged in and charging: minutes omitted even if OS reports a sentinel.
        assert_eq!(
            parse_power_status(1, 8, 82, 3600),
            Some(BatteryBasic { percent: 82, charging: true, plugged_in: true, minutes: None })
        );

        assert_eq!(battery_health_percent(45_000, 50_000), Some(90));
        assert_eq!(battery_health_percent(55_000, 50_000), Some(100));
        assert_eq!(battery_health_percent(0, 50_000), None);
        assert_eq!(battery_health_percent(45_000, 0), None);
    }

    #[test]
    fn exe_name_normalization_strips_extension_paths_and_idle() {
        assert_eq!(normalize_exe_name("Code.exe"), Some(("code.exe".into(), "Code".into())));
        assert_eq!(normalize_exe_name("CHROME.EXE"), Some(("chrome.exe".into(), "CHROME".into())));
        assert_eq!(
            normalize_exe_name(r"C:\Program Files\App\worker.exe"),
            Some(("worker.exe".into(), "worker".into()))
        );
        assert_eq!(normalize_exe_name("System Idle Process"), None);
        assert_eq!(normalize_exe_name("   "), None);
    }

    #[test]
    fn sampler_only_probes_requested_metrics_and_resets_rates() {
        let mut probe = SyntheticProbe { cores: 4, ..Default::default() };
        probe.cpu.push_back(Some(CpuTimes { idle: 100, kernel: 200, user: 100 }));
        probe.cpu.push_back(Some(CpuTimes { idle: 200, kernel: 400, user: 200 }));
        probe.cpu.push_back(Some(CpuTimes { idle: 300, kernel: 600, user: 300 }));
        probe.memory.push_back(Some(Memory { used: 8_000, total: 16_000 }));
        probe.memory.push_back(Some(Memory { used: 9_000, total: 16_000 }));
        probe.memory.push_back(Some(Memory { used: 9_500, total: 16_000 }));

        let mut sampler = SystemSampler::with_probe(probe);
        let t0 = Instant::now();

        // Empty request touches zero probes.
        let empty = sampler.sample_at(SystemRequest::default(), t0);
        assert_eq!(empty, SystemSnapshot::default());

        // Request only CPU + memory: disk, network, battery, and processes must NOT be probed.
        let req = SystemRequest { cpu: true, memory: true, ..Default::default() };
        let s1 = sampler.sample_at(req, t0);
        assert_eq!(s1.cpu, None); // First sample primes the rate.
        assert_eq!(s1.memory, Some(Memory { used: 8_000, total: 16_000 }));
        assert_eq!(s1.disk, None);
        assert_eq!(s1.network, None);
        assert_eq!(s1.battery, None);
        assert!(s1.apps.is_empty());

        // Second sample computes CPU rate: d_kernel=200, d_user=100 => total=300, d_idle=100 => busy=200 => 66.67%.
        let s2 = sampler.sample_at(req, t0 + Duration::from_secs(1));
        assert!((s2.cpu.unwrap() - (200.0 / 300.0 * 100.0)).abs() < 1e-6);

        // Reset clears rate state so next sample primes again rather than averaging across a pause.
        sampler.reset();
        let s3 = sampler.sample_at(req, t0 + Duration::from_secs(60));
        assert_eq!(s3.cpu, None);
        assert_eq!(s3.memory, Some(Memory { used: 9_500, total: 16_000 }));
    }

    #[test]
    fn sampler_groups_apps_tracks_pid_reuse_and_caches_battery_details() {
        let mut probe = SyntheticProbe { cores: 4, ..Default::default() };
        // Two network samples 2s apart.
        probe.net.push_back(Some(NetCounters { down: 10_000, up: 2_000 }));
        probe.net.push_back(Some(NetCounters { down: 50_000, up: 10_000 }));
        // Two battery basic samples, only ONE battery_details call expected within 5 min TTL.
        probe.battery_basic.push_back(Some(BatteryBasic {
            percent: 75,
            charging: false,
            plugged_in: false,
            minutes: Some(180),
        }));
        probe.battery_basic.push_back(Some(BatteryBasic {
            percent: 74,
            charging: false,
            plugged_in: false,
            minutes: Some(175),
        }));
        probe.battery_details.push_back(BatteryDetails { health: Some(92), cycles: Some(140) });
        probe.battery_details.push_back(BatteryDetails { health: Some(10), cycles: Some(999) });

        // Sample 1 processes: two Code.exe processes + one browser.exe.
        probe.processes.push_back(Some(vec![
            ProcessSample {
                pid: 10,
                exe_name: "Code.exe".into(),
                memory: 300_000,
                creation_100ns: Some(1),
                cpu_100ns: Some(10_000_000),
            },
            ProcessSample {
                pid: 11,
                exe_name: "code.exe".into(),
                memory: 200_000,
                creation_100ns: Some(2),
                cpu_100ns: Some(5_000_000),
            },
            ProcessSample {
                pid: 20,
                exe_name: "browser.exe".into(),
                memory: 900_000,
                creation_100ns: Some(3),
                cpu_100ns: Some(20_000_000),
            },
        ]));
        // Sample 2 (2s later on 4 cores = 80_000_000 100ns capacity):
        // PID 10 used +8_000_000 (10% of whole machine), PID 11 reused with new creation_100ns=99 (ignored for delta).
        probe.processes.push_back(Some(vec![
            ProcessSample {
                pid: 10,
                exe_name: "Code.exe".into(),
                memory: 350_000,
                creation_100ns: Some(1),
                cpu_100ns: Some(18_000_000),
            },
            ProcessSample {
                pid: 11,
                exe_name: "code.exe".into(),
                memory: 250_000,
                creation_100ns: Some(99),
                cpu_100ns: Some(1_000_000),
            },
            ProcessSample {
                pid: 20,
                exe_name: "browser.exe".into(),
                memory: 800_000,
                creation_100ns: Some(3),
                cpu_100ns: Some(24_000_000),
            },
        ]));

        let mut sampler = SystemSampler::with_probe(probe);
        let t0 = Instant::now();
        let req = SystemRequest { network: true, battery: true, apps: 2, ..Default::default() };

        let s1 = sampler.sample_at(req, t0);
        assert_eq!(s1.network, None);
        assert_eq!(s1.battery.unwrap().health, Some(92));
        assert_eq!(s1.battery.unwrap().cycles, Some(140));
        assert_eq!(s1.apps.len(), 2);
        assert_eq!(s1.apps[0].id, "browser.exe");
        assert_eq!(s1.apps[0].name, "browser");
        assert_eq!(s1.apps[0].memory, 900_000);
        assert_eq!(s1.apps[0].cpu, None);
        assert_eq!(s1.apps[1].id, "code.exe");
        assert_eq!(s1.apps[1].memory, 500_000);

        let s2 = sampler.sample_at(req, t0 + Duration::from_secs(2));
        let net = s2.network.unwrap();
        assert!((net.down - 20_000.0).abs() < 1e-6);
        assert!((net.up - 4_000.0).abs() < 1e-6);
        // Battery details must still be served from cache (92 / 140).
        assert_eq!(s2.battery.unwrap().health, Some(92));
        assert_eq!(s2.battery.unwrap().cycles, Some(140));
        // App CPU %: browser +4M / 80M = 5%, Code +8M / 80M = 10%.
        assert_eq!(s2.apps[0].id, "browser.exe");
        assert!((s2.apps[0].cpu.unwrap() - 5.0).abs() < 1e-6);
        assert_eq!(s2.apps[1].id, "code.exe");
        assert_eq!(s2.apps[1].memory, 600_000);
        assert!((s2.apps[1].cpu.unwrap() - 10.0).abs() < 1e-6);
    }

    #[test]
    fn json_serialization_uses_camel_case_contract() {
        let snap = SystemSnapshot {
            cpu: Some(32.5),
            memory: Some(Memory { used: 1024, total: 2048 }),
            disk: Some(Disk { total: 5000, free: 2000 }),
            network: Some(Network { down: 1200.0, up: 300.0 }),
            battery: Some(Battery {
                percent: 88,
                charging: false,
                plugged_in: true,
                minutes: None,
                health: Some(95),
                cycles: Some(42),
            }),
            apps: vec![App { id: "code.exe".into(), name: "Code".into(), memory: 4096, cpu: Some(4.2) }],
        };
        let json = serde_json::to_string(&snap).unwrap();
        assert!(json.contains("\"pluggedIn\":true"));
        assert!(json.contains("\"name\":\"Code\""));
        assert!(!json.contains("plugged_in"));

        let req: SystemRequest = serde_json::from_str(r#"{"cpu":true,"apps":4}"#).unwrap();
        assert!(req.cpu);
        assert!(!req.memory);
        assert_eq!(req.apps, 4);
    }

    #[cfg(windows)]
    #[test]
    fn native_windows_smoke_reads_real_counters_without_paths() {
        let mut sampler = SystemSampler::new();
        let req = SystemRequest::everything(4);
        let first = sampler.sample(req);
        let mem = first.memory.expect("Windows machine reports physical memory");
        assert!(mem.total > 0);
        assert!(mem.used <= mem.total);

        let disk = first.disk.expect("Windows machine reports system drive");
        assert!(disk.total > 0);
        assert!(disk.free <= disk.total);

        if let Some(battery) = first.battery {
            assert!(battery.percent <= 100);
        }

        std::thread::sleep(Duration::from_millis(80));
        let second = sampler.sample(req);
        if let Some(cpu) = second.cpu {
            assert!((0.0..=100.0).contains(&cpu));
        }
        assert!(second.apps.len() <= 4);
        for app in &second.apps {
            assert!(!app.name.is_empty());
            assert!(!app.name.contains('\\'));
            assert!(!app.name.contains('/'));
            assert!(!app.name.to_ascii_lowercase().ends_with(".exe"));
            assert!(app.memory > 0);
        }
    }
}
