//! 90 kHz 视频 RTP 源节奏学习器：先于入口合并运行，完整保留传输节奏与缺帧事实。

/// 源视频传输节奏分类。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TransportCadence {
    #[default]
    Unknown,
    Fps30,
    Fps60,
    Custom(u16),
}

/// 每次解码完成观测的结果。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SourceObservation {
    pub rtp_delta_ms: Option<f64>,
    pub source_gap: bool,
    pub cadence: TransportCadence,
    pub estimated_fps: Option<f64>,
}

/// 维护 8 样本 90 kHz RTP 滚动窗口，支持 32 位回绕与 SSRC 重基线。
#[derive(Clone, Debug, Default)]
pub struct SourceDescriptor {
    last_ssrc: Option<u32>,
    last_rtp: Option<u32>,
    deltas_ms: [f64; 8],
    cursor: usize,
    count: usize,
    pub source_gap_count: u64,
    pub cadence: TransportCadence,
    pub estimated_fps: Option<f64>,
}

impl SourceDescriptor {
    pub fn reset(&mut self) {
        *self = Self::default();
    }

    pub fn observe_decoded(&mut self, ssrc: u32, rtp: u32) -> SourceObservation {
        if self.last_ssrc.is_some_and(|prev| prev != ssrc) {
            self.reset();
        }
        self.last_ssrc = Some(ssrc);

        let Some(prev_rtp) = self.last_rtp else {
            self.last_rtp = Some(rtp);
            return SourceObservation {
                rtp_delta_ms: None,
                source_gap: false,
                cadence: self.cadence,
                estimated_fps: self.estimated_fps,
            };
        };

        let ticks = rtp.wrapping_sub(prev_rtp);
        // 0 表示重复帧；大于 0x8000_0000 视为逆序；超过 2 秒（180_000 ticks）视为重基线跳变。
        if ticks == 0 || ticks >= 0x8000_0000 {
            return SourceObservation {
                rtp_delta_ms: None,
                source_gap: false,
                cadence: self.cadence,
                estimated_fps: self.estimated_fps,
            };
        }
        self.last_rtp = Some(rtp);

        if ticks > 180_000 {
            self.count = 0;
            self.cursor = 0;
            self.source_gap_count += 1;
            return SourceObservation {
                rtp_delta_ms: None,
                source_gap: true,
                cadence: self.cadence,
                estimated_fps: self.estimated_fps,
            };
        }

        let delta_ms = (ticks as f64) / 90.0;
        let expected_ms = self.estimated_fps.map(|fps| 1000.0 / fps);
        let source_gap = expected_ms.is_some_and(|exp| delta_ms > exp * 1.75);
        if source_gap {
            self.source_gap_count += 1;
        } else if (4.0..=100.0).contains(&delta_ms) {
            self.deltas_ms[self.cursor] = delta_ms;
            self.cursor = (self.cursor + 1) % self.deltas_ms.len();
            self.count = (self.count + 1).min(self.deltas_ms.len());
            self.recompute();
        }

        SourceObservation {
            rtp_delta_ms: Some(delta_ms),
            source_gap,
            cadence: self.cadence,
            estimated_fps: self.estimated_fps,
        }
    }

    fn recompute(&mut self) {
        if self.count < 3 {
            return;
        }
        let mut sorted = self.deltas_ms[..self.count].to_vec();
        sorted.sort_by(|a, b| a.total_cmp(b));
        let median_ms = sorted[sorted.len() / 2];
        if median_ms <= 0.0 || !median_ms.is_finite() {
            return;
        }
        let fps = 1000.0 / median_ms;
        self.estimated_fps = Some(fps);
        self.cadence = if (26.0..=34.0).contains(&fps) {
            TransportCadence::Fps30
        } else if (54.0..=66.0).contains(&fps) {
            TransportCadence::Fps60
        } else {
            TransportCadence::Custom(fps.round().clamp(1.0, 240.0) as u16)
        };
    }
}
