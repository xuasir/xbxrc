//! 双模式解码帧入口窗口：直通模式 1 槽 `latest-only`，帧生成模式 4 槽按展开 RTP 排序窗口。

/// 入口缓冲模式。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum IngressWindowMode {
    /// 低延迟直通：永远保留最新 1 帧，覆盖计数精确记账。
    #[default]
    LatestOnly,
    /// 帧生成固定前瞻：容量 4 的按 RTP 排序窗口，满载保住已固定配对 A/B 与最新输入。
    OrderedRtpWindow { capacity: usize },
}

#[derive(Clone, Debug)]
pub struct QueuedFrame<T> {
    pub rtp: u32,
    pub pinned: bool,
    pub payload: T,
}

#[derive(Clone, Debug)]
pub struct FrameHistoryWindow<T> {
    mode: IngressWindowMode,
    items: Vec<QueuedFrame<T>>,
    pub overwritten_count: u64,
    pub overflow_drop_count: u64,
}

impl<T> Default for FrameHistoryWindow<T> {
    fn default() -> Self {
        Self::new(IngressWindowMode::LatestOnly)
    }
}

impl<T> FrameHistoryWindow<T> {
    pub fn new(mode: IngressWindowMode) -> Self {
        Self {
            mode,
            items: Vec::with_capacity(4),
            overwritten_count: 0,
            overflow_drop_count: 0,
        }
    }

    pub fn mode(&self) -> IngressWindowMode {
        self.mode
    }

    pub fn set_mode(&mut self, mode: IngressWindowMode) {
        if self.mode == mode {
            return;
        }
        self.mode = mode;
        if matches!(mode, IngressWindowMode::LatestOnly) && self.items.len() > 1 {
            let latest = self.items.pop();
            self.overwritten_count += self.items.len() as u64;
            self.items.clear();
            if let Some(frame) = latest {
                self.items.push(frame);
            }
        }
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub fn clear(&mut self) {
        self.items.clear();
    }

    /// 入队一帧；返回被替换或溢出淘汰的旧帧（便于调用方释放硬件表面引用）。
    pub fn push(&mut self, rtp: u32, payload: T) -> Option<T> {
        match self.mode {
            IngressWindowMode::LatestOnly => {
                let evicted = self.items.pop().map(|entry| {
                    self.overwritten_count += 1;
                    entry.payload
                });
                self.items.push(QueuedFrame {
                    rtp,
                    pinned: false,
                    payload,
                });
                evicted
            }
            IngressWindowMode::OrderedRtpWindow { capacity } => {
                let cap = capacity.max(2);
                let mut evicted = None;
                if self.items.len() >= cap {
                    // 优先淘汰最旧的非 pinned 项，保住正在参与光流计算的 A/B 与最新帧。
                    let victim_idx = self.items.iter().position(|item| !item.pinned).unwrap_or(0);
                    evicted = Some(self.items.remove(victim_idx).payload);
                    self.overflow_drop_count += 1;
                }
                let insert_at = self
                    .items
                    .iter()
                    .position(|existing| rtp_is_before(rtp, existing.rtp))
                    .unwrap_or(self.items.len());
                self.items.insert(
                    insert_at,
                    QueuedFrame {
                        rtp,
                        pinned: false,
                        payload,
                    },
                );
                evicted
            }
        }
    }

    pub fn pin_rtp(&mut self, rtp: u32, pinned: bool) {
        if let Some(item) = self.items.iter_mut().find(|item| item.rtp == rtp) {
            item.pinned = pinned;
        }
    }

    pub fn pop_next(&mut self) -> Option<QueuedFrame<T>> {
        if self.items.is_empty() {
            None
        } else {
            Some(self.items.remove(0))
        }
    }

    pub fn rtps(&self) -> Vec<u32> {
        self.items.iter().map(|item| item.rtp).collect()
    }
}

/// 按 32 位 RTP 回绕语义比较 `a` 是否早于 `b`。
pub fn rtp_is_before(a: u32, b: u32) -> bool {
    let diff = b.wrapping_sub(a);
    diff > 0 && diff < 0x8000_0000
}
