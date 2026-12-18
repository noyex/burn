//! What the panel gets: one reading of the machine. Every part is optional, and a part that
//! couldn't be read (no battery, no previous reading to take a rate from, an API that failed) is
//! `None`, never a made-up number. Mirrors `SystemSnapshot` in the Mac app's `SystemStats.swift`.

use serde::{Deserialize, Serialize};

/// Which parts to read. A part nobody shows is not read at all.
#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq)]
#[serde(default, rename_all = "camelCase")]
pub struct SystemRequest {
    pub cpu: bool,
    pub memory: bool,
    pub disk: bool,
    pub network: bool,
    pub battery: bool,
    /// How many of the busiest apps to list; 0 skips the process scan.
    pub apps: usize,
}

impl SystemRequest {
    /// Most apps one reading lists.
    pub const MAX_APPS: usize = 20;

    pub fn everything(apps: usize) -> Self {
        Self { cpu: true, memory: true, disk: true, network: true, battery: true, apps }
    }

    /// True when no part of the machine was asked for.
    pub fn is_empty(self) -> bool {
        !self.cpu && !self.memory && !self.disk && !self.network && !self.battery && self.apps == 0
    }

    /// Requested app count clamped to `MAX_APPS`.
    pub fn clamped_apps(self) -> usize {
        self.apps.min(Self::MAX_APPS)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemSnapshot {
    /// Share of the whole machine busy, 0...100. `None` until two readings exist.
    pub cpu: Option<f64>,
    pub memory: Option<Memory>,
    pub disk: Option<Disk>,
    /// Bytes per second over Ethernet and Wi-Fi. `None` until two readings exist.
    pub network: Option<Network>,
    /// `None` on a machine without a battery.
    pub battery: Option<Battery>,
    /// The busiest apps by memory, biggest first. Empty when not asked for or not readable.
    pub apps: Vec<App>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Memory {
    /// Total minus what Windows calls available, like "In use" in Task Manager.
    pub used: u64,
    pub total: u64,
}

/// The system drive.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Disk {
    pub total: u64,
    /// Free space available to the current user.
    pub free: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Network {
    pub down: f64,
    pub up: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Battery {
    pub percent: u8,
    pub charging: bool,
    pub plugged_in: bool,
    /// Minutes to empty. Only while on battery, and only when Windows has an estimate.
    pub minutes: Option<u32>,
    /// Full charge capacity against the design capacity, 0...100, when the driver reports both.
    pub health: Option<u8>,
    /// Charge cycles, when the driver reports them.
    pub cycles: Option<u32>,
}

/// All processes of one executable, summed.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct App {
    /// The lowercased executable file name, stable between readings.
    pub id: String,
    /// The executable name without `.exe`. Never a path or a command line.
    pub name: String,
    /// Private working set in bytes.
    pub memory: u64,
    /// Share of the whole machine, 0...100. `None` until the app has two readings.
    pub cpu: Option<f64>,
}
