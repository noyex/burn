//! Pure counter math and process aggregation, independent of Win32 so every edge case
//! (counter wrap, first reading, PID reuse, exe grouping, battery capacity ratios) is tested
//! deterministically with synthetic inputs on every OS.

use crate::model::{App, Battery, Disk, Memory, Network};
use std::collections::HashMap;
use std::time::Duration;

/// Cumulative system CPU ticks as returned by `GetSystemTimes` (100-ns units).
/// On Windows, `kernel` includes `idle`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CpuTimes {
    pub idle: u64,
    pub kernel: u64,
    pub user: u64,
}

/// Cumulative 64-bit network octets across active Ethernet and Wi-Fi hardware interfaces.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NetCounters {
    pub down: u64,
    pub up: u64,
}

/// Basic battery state from `GetSystemPowerStatus`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BatteryBasic {
    pub percent: u8,
    pub charging: bool,
    pub plugged_in: bool,
    pub minutes: Option<u32>,
}

/// Slower-changing battery health and cycle count from battery device IOCTLs.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct BatteryDetails {
    pub health: Option<u8>,
    pub cycles: Option<u32>,
}

/// Unique key for a live process instance so PID reuse cannot skew CPU deltas.
#[derive(Clone, Copy, Debug, Hash, PartialEq, Eq)]
pub struct ProcessKey {
    pub pid: u32,
    pub creation_100ns: u64,
}

/// Raw per-process reading using only the executable filename (never a full path or command line).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProcessSample {
    pub pid: u32,
    pub exe_name: String,
    pub memory: u64,
    pub creation_100ns: Option<u64>,
    pub cpu_100ns: Option<u64>,
}

/// Share of the whole machine busy between `prev` and `curr`, 0...100.
/// Returns `None` if no ticks elapsed or any counter went backwards.
pub fn cpu_busy_percent(prev: CpuTimes, curr: CpuTimes) -> Option<f64> {
    if curr.idle < prev.idle || curr.kernel < prev.kernel || curr.user < prev.user {
        return None;
    }
    let d_idle = curr.idle - prev.idle;
    let d_kernel = curr.kernel - prev.kernel;
    let d_user = curr.user - prev.user;
    // In Win32 `GetSystemTimes`, `kernel` includes `idle`.
    let total = d_kernel.saturating_add(d_user);
    if total == 0 {
        return None;
    }
    let busy = total.saturating_sub(d_idle);
    Some((busy as f64 / total as f64 * 100.0).clamp(0.0, 100.0))
}

/// Memory "In use" from total and available physical bytes.
pub fn memory_reading(total: u64, available: u64) -> Option<Memory> {
    if total == 0 {
        return None;
    }
    let used = total.saturating_sub(available.min(total));
    Some(Memory { used, total })
}

/// System drive capacity and free space available to the current user.
pub fn disk_reading(total: u64, free: u64) -> Option<Disk> {
    if total == 0 {
        return None;
    }
    Some(Disk { total, free: free.min(total) })
}

/// Bytes per second between two cumulative readings over `elapsed`.
/// A counter that went down (adapter reset/reconnect) contributes 0 instead of wrapping.
pub fn network_rate(prev: NetCounters, curr: NetCounters, elapsed: Duration) -> Option<Network> {
    let seconds = elapsed.as_secs_f64();
    if !seconds.is_finite() || seconds <= 0.0 {
        return None;
    }
    let down = curr.down.saturating_sub(prev.down) as f64 / seconds;
    let up = curr.up.saturating_sub(prev.up) as f64 / seconds;
    Some(Network { down, up })
}

/// Interprets raw fields of `SYSTEM_POWER_STATUS` into `BatteryBasic`, or `None` when absent/unknown.
pub fn parse_power_status(
    ac_line_status: u8,
    battery_flag: u8,
    battery_life_percent: u8,
    battery_life_time_secs: u32,
) -> Option<BatteryBasic> {
    const BATTERY_FLAG_CHARGING: u8 = 8;
    const BATTERY_FLAG_NO_SYSTEM_BATTERY: u8 = 128;
    const UNKNOWN_U8: u8 = 255;

    if battery_flag == UNKNOWN_U8 || (battery_flag & BATTERY_FLAG_NO_SYSTEM_BATTERY) != 0 {
        return None;
    }
    if battery_life_percent > 100 {
        return None;
    }
    let plugged_in = ac_line_status == 1;
    let charging = (battery_flag & BATTERY_FLAG_CHARGING) != 0;
    let minutes = if !plugged_in && !charging && battery_life_time_secs != u32::MAX && battery_life_time_secs > 0 {
        Some((battery_life_time_secs / 60).max(1))
    } else {
        None
    };
    Some(BatteryBasic { percent: battery_life_percent, charging, plugged_in, minutes })
}

/// Combines basic power status with cached battery health/cycle details.
pub fn combine_battery(basic: BatteryBasic, details: BatteryDetails) -> Battery {
    Battery {
        percent: basic.percent,
        charging: basic.charging,
        plugged_in: basic.plugged_in,
        minutes: basic.minutes,
        health: details.health,
        cycles: details.cycles,
    }
}

/// Full charge capacity as a percentage of designed capacity, 0...100.
pub fn battery_health_percent(full_charged_capacity: u32, designed_capacity: u32) -> Option<u8> {
    if full_charged_capacity == 0 || designed_capacity == 0 {
        return None;
    }
    let pct = ((u64::from(full_charged_capacity) * 100) / u64::from(designed_capacity)).min(100);
    Some(pct as u8)
}

/// Normalizes a process executable name into `(id, display_name)`.
/// Defensively strips any path separator and `.exe` suffix, and rejects idle pseudo-processes.
pub fn normalize_exe_name(raw: &str) -> Option<(String, String)> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    // Never retain any directory segment even if passed unexpectedly.
    let base = trimmed.rsplit(['\\', '/']).next().unwrap_or(trimmed).trim();
    if base.is_empty() {
        return None;
    }
    let lower = base.to_ascii_lowercase();
    if lower == "system idle process" || lower == "[system process]" || lower == "idle" {
        return None;
    }
    let display =
        if lower.ends_with(".exe") && base.len() > 4 { base[..base.len() - 4].to_string() } else { base.to_string() };
    if display.is_empty() {
        return None;
    }
    Some((lower, display))
}

/// Aggregates process samples by executable name, computes per-app CPU % when a prior sample
/// exists, sorts by memory descending, and returns the updated per-process CPU time table.
pub fn aggregate_apps(
    samples: &[ProcessSample],
    prev_times: &HashMap<ProcessKey, u64>,
    elapsed: Option<Duration>,
    logical_cores: usize,
    top: usize,
) -> (Vec<App>, HashMap<ProcessKey, u64>) {
    let mut next_times = HashMap::with_capacity(samples.len());
    let wall_100ns = elapsed.and_then(|d| {
        let nanos = d.as_nanos();
        if nanos == 0 { None } else { Some((nanos as f64) / 100.0) }
    });
    let cores = logical_cores.max(1) as f64;

    struct Group {
        name: String,
        memory: u64,
        cpu_100ns: u64,
        has_cpu_delta: bool,
    }

    let mut groups: HashMap<String, Group> = HashMap::new();

    for sample in samples {
        let Some((id, display_name)) = normalize_exe_name(&sample.exe_name) else {
            continue;
        };

        let mut delta_100ns: Option<u64> = None;
        if let (Some(creation), Some(cpu_now)) = (sample.creation_100ns, sample.cpu_100ns) {
            let key = ProcessKey { pid: sample.pid, creation_100ns: creation };
            next_times.insert(key, cpu_now);
            if wall_100ns.is_some()
                && let Some(&cpu_prev) = prev_times.get(&key)
                && cpu_now >= cpu_prev
            {
                delta_100ns = Some(cpu_now - cpu_prev);
            }
        }

        let entry = groups.entry(id).or_insert_with(|| Group {
            name: display_name,
            memory: 0,
            cpu_100ns: 0,
            has_cpu_delta: false,
        });
        entry.memory = entry.memory.saturating_add(sample.memory);
        if let Some(d) = delta_100ns {
            entry.cpu_100ns = entry.cpu_100ns.saturating_add(d);
            entry.has_cpu_delta = true;
        }
    }

    if top == 0 {
        return (Vec::new(), next_times);
    }

    let mut apps: Vec<App> = groups
        .into_iter()
        .filter(|(_, g)| g.memory > 0)
        .map(|(id, g)| {
            let cpu = match (wall_100ns, g.has_cpu_delta) {
                (Some(wall), true) => Some(((g.cpu_100ns as f64) / (wall * cores) * 100.0).clamp(0.0, 100.0)),
                _ => None,
            };
            App { id, name: g.name, memory: g.memory, cpu }
        })
        .collect();

    apps.sort_by(|a, b| b.memory.cmp(&a.memory).then_with(|| a.id.cmp(&b.id)));
    apps.truncate(top);
    (apps, next_times)
}
