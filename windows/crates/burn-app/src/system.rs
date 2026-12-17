//! On-demand holder for `burn_system::SystemSampler`.
//! Never starts a background thread or persists readings; resets rate state lock-free when the
//! panel hides so reopening after a pause never averages across the gap.

use burn_system::{SystemRequest, SystemSampler, SystemSnapshot};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

pub struct SystemMetrics {
    sampler: Mutex<SystemSampler>,
    reset_pending: AtomicBool,
}

impl Default for SystemMetrics {
    fn default() -> Self {
        Self::new()
    }
}

impl SystemMetrics {
    pub fn new() -> Self {
        Self { sampler: Mutex::new(SystemSampler::new()), reset_pending: AtomicBool::new(false) }
    }

    /// Marks rate state for reset without blocking the UI thread.
    pub fn mark_reset(&self) {
        self.reset_pending.store(true, Ordering::Release);
    }

    /// Reads only the requested metrics, resetting first if the panel hid since the last sample.
    pub fn sample(&self, request: SystemRequest) -> SystemSnapshot {
        let mut sampler = self.sampler.lock().unwrap_or_else(|e| e.into_inner());
        if self.reset_pending.swap(false, Ordering::AcqRel) {
            sampler.reset();
        }
        sampler.sample(request)
    }
}
