//! 从实际写进 ZIP 的记录复算证据覆盖，采集声明与持久化事实分别计量。
use serde_json::{json, Value};

#[derive(Default)]
pub(super) struct ExportQuality {
    health_rows: u64,
    last_health: Option<u64>,
    missing_health: u64,
    elapsed_ms: f64,
    valid_ms: f64,
    max_sample_gap_ms: f64,
    started: bool,
    cleanup: bool,
    summary: bool,
    producer_degraded: bool,
    writer_loss: bool,
    diagnostic_cost: Value,
}

impl ExportQuality {
    pub fn observe(&mut self, row: &Value) {
        let payload = &row["payload"];
        match row["event"].as_str() {
            Some("streamLogStarted") => self.started = true,
            Some("executionCleanupObserved") => {
                self.cleanup = payload["cleanupState"] == "completed";
                self.producer_degraded |= payload["producerStatus"] != "flushed";
            }
            Some("playbackSessionSummary") => {
                self.summary |= payload["ended"] == true;
                self.diagnostic_cost = json!({"scope":"cumulative producer lifetime; synchronous construction and RPC submission; ACK wait includes backend scheduling",
                    "constructionCpuTotalMs":payload["trace"]["constructionCpuTotalMs"],
                    "constructionCpuMaxMs":payload["trace"]["constructionCpuMaxMs"],
                    "batchSendCpuMaxMs":payload["trace"]["batchSendCpuMaxMs"],
                    "submittedBytes":payload["trace"]["submittedBytes"],"ackWaitMaxMs":payload["trace"]["ackWaitMaxMs"]});
            }
            Some("traceBudgetNotice") => {
                self.writer_loss |= [
                    "keyDropped",
                    "essentialDropped",
                    "oversizedDropped",
                    "ioDropped",
                    "configurationDropped",
                ]
                .iter()
                .any(|key| payload[*key].as_u64().unwrap_or(0) > 0);
            }
            Some("browserPlaybackHealthObserved") => {
                self.health_rows += 1;
                if let Some(sequence) = payload["healthSequence"].as_u64() {
                    // 健康序号属于播放观测生命周期，重启后的新1号窗口另起范围。
                    if let Some(previous) = self.last_health {
                        if sequence > previous {
                            self.missing_health += sequence.saturating_sub(previous + 1);
                        }
                    } else if self.started {
                        self.missing_health += sequence.saturating_sub(1);
                    }
                    self.last_health = Some(sequence);
                }
                self.elapsed_ms += payload["coverage"]["elapsedMs"].as_f64().unwrap_or(0.0);
                self.valid_ms += payload["coverage"]["validMs"].as_f64().unwrap_or(0.0);
                self.max_sample_gap_ms = self.max_sample_gap_ms.max(
                    payload["coverage"]["maxSampleGapMs"]
                        .as_f64()
                        .unwrap_or(0.0),
                );
            }
            _ => {}
        }
    }

    pub fn manifest(
        &self,
        selection: &Value,
        truncated: bool,
        invalid: u64,
        flushed: bool,
    ) -> Value {
        let storage_loss = selection["session"]["storageDroppedRows"]
            .as_u64()
            .unwrap_or(0)
            > 0
            || selection["missingSourceSegments"].as_u64().unwrap_or(0) > 0;
        let degraded = truncated
            || storage_loss
            || invalid > 0
            || self.missing_health > 0
            || self.producer_degraded
            || self.writer_loss
            || !flushed;
        json!({"status":if self.health_rows==0 {"insufficient-evidence"} else if degraded {"degraded"} else {"available"},
            "healthRows":self.health_rows,"missingHealthSequences":self.missing_health,
            "sampleElapsedMs":self.elapsed_ms,"validSampleMs":self.valid_ms,
            "sampleCoverageRatio":if self.elapsed_ms>0.0 {Some(self.valid_ms/self.elapsed_ms)} else {None},
            "maxSampleGapMs":self.max_sample_gap_ms,"startObserved":self.started,"cleanupObserved":self.cleanup,
            "endedPlaybackSummaryObserved":self.summary,"producerDrainDegraded":self.producer_degraded,"writerLossObserved":self.writer_loss,
            "sessionState":selection["session"]["state"],"storageTruncated":storage_loss,
            "lifecycleCoverage":if !self.started {"partial-beginning"} else if self.cleanup {"complete"} else if selection["session"]["state"]=="active" {"active"} else {"interrupted"},
            "diagnosticCost":self.diagnostic_cost,
            "scope":"exported rows; media coverage and persistence continuity measured separately"})
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn counts_persisted_gaps_and_sample_coverage_independently() {
        let mut quality = ExportQuality::default();
        for sequence in [1, 3] {
            quality.observe(&json!({"event":"browserPlaybackHealthObserved","payload":{"healthSequence":sequence,"coverage":{"elapsedMs":1000,"validMs":750,"maxSampleGapMs":250}}}));
        }
        let result = quality.manifest(&json!({}), false, 0, true);
        assert_eq!(result["healthRows"], 2);
        assert_eq!(result["missingHealthSequences"], 1);
        assert_eq!(result["sampleCoverageRatio"], 0.75);
        assert_eq!(result["status"], "degraded");
        let mut window = ExportQuality::default();
        window.observe(
            &json!({"event":"browserPlaybackHealthObserved","payload":{"healthSequence":301}}),
        );
        assert_eq!(
            window.manifest(&json!({}), false, 0, true)["missingHealthSequences"],
            0
        );
        assert_eq!(
            ExportQuality::default().manifest(&json!({}), false, 0, true)["status"],
            "insufficient-evidence"
        );
    }
}
