//! 32 槽 O(1) 成本窗口（失鲜保留确认值）与显式纹理字节硬租约（RAII 归还）。

use parking_lot::Mutex;
use std::sync::Arc;

/// 桌面端默认私有纹理池硬上限：256 MiB。
pub const DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES: u64 = 256 * 1024 * 1024;

/// 固定 32 槽成本窗：O(1) 写入，冷启动或每 250 ms 刷新一次 P95；失鲜时保留上次确认值避免震荡。
#[derive(Clone, Debug)]
pub struct CostWindow {
    values: [f64; 32],
    cursor: usize,
    count: usize,
    p95: f64,
    last_confirmed_p95: Option<f64>,
    last_at_ms: f64,
    refreshed_at_ms: f64,
}

impl Default for CostWindow {
    fn default() -> Self {
        Self {
            values: [0.0; 32],
            cursor: 0,
            count: 0,
            p95: 0.0,
            last_confirmed_p95: None,
            last_at_ms: 0.0,
            refreshed_at_ms: 0.0,
        }
    }
}

impl CostWindow {
    pub fn reset(&mut self) {
        *self = Self::default();
    }

    pub fn observe(&mut self, ms: f64, now_ms: f64) {
        if !ms.is_finite() || ms < 0.0 || !now_ms.is_finite() {
            return;
        }
        self.values[self.cursor] = ms;
        self.cursor = (self.cursor + 1) % self.values.len();
        self.count = (self.count + 1).min(self.values.len());
        self.last_at_ms = now_ms;
        if self.count <= 4 || now_ms - self.refreshed_at_ms >= 250.0 {
            let mut ordered = self.values[..self.count].to_vec();
            ordered.sort_by(|a, b| a.total_cmp(b));
            let idx = ((self.count as f64 * 0.95).ceil() as usize)
                .saturating_sub(1)
                .min(self.count - 1);
            self.p95 = ordered[idx];
            self.last_confirmed_p95 = Some(self.p95);
            self.refreshed_at_ms = now_ms;
        }
    }

    pub fn is_fresh(&self, now_ms: f64, max_age_ms: f64) -> bool {
        self.count > 0 && now_ms >= self.last_at_ms && (now_ms - self.last_at_ms) <= max_age_ms
    }

    /// 优先返回新鲜 P95；超过 `max_age_ms` 失鲜时保留上次确认值，避免周期性抖动。
    pub fn estimate(&self, now_ms: f64, initial_ms: f64, max_age_ms: f64) -> f64 {
        if self.is_fresh(now_ms, max_age_ms) {
            self.p95
        } else {
            self.last_confirmed_p95.unwrap_or(initial_ms)
        }
    }

    pub fn p95(&self) -> f64 {
        self.p95
    }
}

/// 私有增强纹理与在途票据共享的显式显存字节预算。
#[derive(Clone, Debug)]
pub struct MemoryBudget {
    inner: Arc<Mutex<u64>>,
    capacity: u64,
}

impl Default for MemoryBudget {
    fn default() -> Self {
        Self::new(DEFAULT_DESKTOP_TEXTURE_BUDGET_BYTES)
    }
}

impl MemoryBudget {
    pub fn new(capacity: u64) -> Self {
        Self {
            inner: Arc::new(Mutex::new(0)),
            capacity,
        }
    }

    pub fn capacity(&self) -> u64 {
        self.capacity
    }

    pub fn allocated_bytes(&self) -> u64 {
        *self.inner.lock()
    }

    pub fn try_reserve(&self, bytes: u64) -> Option<MemoryLease> {
        if bytes == 0 {
            return None;
        }
        let mut allocated = self.inner.lock();
        if bytes > self.capacity.saturating_sub(*allocated) {
            return None;
        }
        *allocated += bytes;
        Some(MemoryLease {
            inner: Arc::clone(&self.inner),
            bytes,
        })
    }
}

/// RAII 显存租约：Drop 时自动归还字节额度。
#[derive(Debug)]
pub struct MemoryLease {
    inner: Arc<Mutex<u64>>,
    bytes: u64,
}

impl MemoryLease {
    pub fn bytes(&self) -> u64 {
        self.bytes
    }
}

impl Drop for MemoryLease {
    fn drop(&mut self) {
        let mut allocated = self.inner.lock();
        *allocated = allocated.saturating_sub(self.bytes);
    }
}
