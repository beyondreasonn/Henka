use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, LazyLock, Mutex};

const MAX_RETAINED_JOBS: usize = 64;

/// A snapshot of a conversion job's progress, pollable over JNI by job id.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ProgressSnapshot {
    pub job_id: String,
    pub percent: u8,
    pub stage: String,
    pub active: bool,
    pub cancelled: bool,
}

pub struct JobControl {
    pub id: String,
    percent: AtomicU32,
    stage: Mutex<String>,
    cancelled: AtomicBool,
    active: AtomicBool,
}

impl JobControl {
    fn new(id: &str) -> Self {
        Self {
            id: id.to_string(),
            percent: AtomicU32::new(0),
            stage: Mutex::new("Queued".to_string()),
            cancelled: AtomicBool::new(false),
            active: AtomicBool::new(true),
        }
    }

    pub fn set(&self, percent: u8, stage: &str) {
        let clamped = percent.min(100) as u32;
        // Progress must never move backwards visually.
        let mut current = self.percent.load(Ordering::Relaxed);
        while clamped > current {
            match self.percent.compare_exchange_weak(
                current,
                clamped,
                Ordering::Relaxed,
                Ordering::Relaxed,
            ) {
                Ok(_) => break,
                Err(actual) => current = actual,
            }
        }
        if let Ok(mut guard) = self.stage.lock() {
            *guard = stage.to_string();
        }
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    pub fn finish(&self, final_stage: &str) {
        if !self.is_cancelled() {
            self.set(100, final_stage);
        }
        self.active.store(false, Ordering::SeqCst);
    }

    pub fn snapshot(&self) -> ProgressSnapshot {
        let active = self.active.load(Ordering::SeqCst);
        ProgressSnapshot {
            job_id: self.id.clone(),
            percent: self.percent.load(Ordering::Relaxed).min(100) as u8,
            stage: self
                .stage
                .lock()
                .map(|g| g.clone())
                .unwrap_or_else(|_| "Working".to_string()),
            active,
            cancelled: self.is_cancelled(),
        }
    }
}

struct Registry {
    jobs: HashMap<String, Arc<JobControl>>,
    finished_order: VecDeque<String>,
    early_cancels: HashSet<String>,
}

static REGISTRY: LazyLock<Mutex<Registry>> = LazyLock::new(|| {
    Mutex::new(Registry {
        jobs: HashMap::new(),
        finished_order: VecDeque::new(),
        early_cancels: HashSet::new(),
    })
});

/// Register (or replace) the job control for `job_id`. Cancellation requested before the job
/// started is honoured by marking the new control cancelled immediately.
pub fn register(job_id: &str) -> Arc<JobControl> {
    let control = Arc::new(JobControl::new(job_id));
    if let Ok(mut reg) = REGISTRY.lock() {
        if reg.early_cancels.remove(job_id) {
            control.cancel();
        }
        reg.jobs.insert(job_id.to_string(), Arc::clone(&control));
    }
    control
}

/// Mark a job as finished and bound the number of retained finished snapshots.
pub fn finish(job_id: &str, final_stage: &str) {
    if let Ok(mut reg) = REGISTRY.lock() {
        if let Some(control) = reg.jobs.get(job_id) {
            control.finish(final_stage);
        }
        reg.finished_order.push_back(job_id.to_string());
        while reg.finished_order.len() > MAX_RETAINED_JOBS {
            if let Some(old) = reg.finished_order.pop_front() {
                reg.jobs.remove(&old);
            }
        }
        // Remove finished jobs that are not tracked in the order queue to avoid leaks.
        let tracked: HashSet<String> = reg.finished_order.iter().cloned().collect();
        reg.jobs.retain(|id, c| c.snapshot().active || tracked.contains(id));
    }
}

/// Request cancellation. Works whether the job is already running or about to start.
pub fn cancel(job_id: &str) {
    if let Ok(mut reg) = REGISTRY.lock() {
        if let Some(control) = reg.jobs.get(job_id) {
            control.cancel();
        } else {
            // Bound early-cancel memory; the UI only cancels jobs it just submitted.
            if reg.early_cancels.len() > 256 {
                reg.early_cancels.clear();
            }
            reg.early_cancels.insert(job_id.to_string());
        }
    }
}

pub fn snapshot(job_id: &str) -> Option<ProgressSnapshot> {
    REGISTRY
        .lock()
        .ok()
        .and_then(|reg| reg.jobs.get(job_id).map(|c| c.snapshot()))
}

pub fn run_tracked<T>(request: &crate::model::ConvertRequest, work: impl FnOnce(&dyn Fn(u8, &str), &dyn Fn() -> bool) -> T) -> T {
    let control = register(&request.job_id);
    let progress = |percent: u8, stage: &str| control.set(percent, stage);
    let is_cancelled = || control.is_cancelled();
    let result = work(&progress, &is_cancelled);
    let stage = if control.is_cancelled() {
        "Cancelled"
    } else {
        "Finished"
    };
    finish(&request.job_id, stage);
    result
}

/// A no-op control for untracked calls such as CLI runs and tests.
pub fn untracked() -> (impl Fn(u8, &str), impl Fn() -> bool) {
    (|_p: u8, _s: &str| {}, || false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn progress_is_monotonic_and_tracks_cancel() {
        let c = register("job-test-1");
        c.set(10, "Reading");
        c.set(5, "Should not lower");
        let snap = snapshot("job-test-1").unwrap();
        assert_eq!(snap.percent, 10);
        assert!(snap.active);
        cancel("job-test-1");
        assert!(c.is_cancelled());
        finish("job-test-1", "Cancelled");
        let snap = snapshot("job-test-1").unwrap();
        assert!(!snap.active);
        assert!(snap.cancelled);
    }

    #[test]
    fn early_cancel_is_applied() {
        cancel("job-early-cancel");
        let c = register("job-early-cancel");
        assert!(c.is_cancelled());
    }
}
