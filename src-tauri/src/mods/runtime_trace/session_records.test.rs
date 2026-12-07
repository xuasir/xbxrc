use super::*;

fn row(event: &str, at: u64, payload: Value) -> Vec<u8> {
    let mut bytes = serde_json::to_vec(&json!({"schemaVersion":3,"traceRunId":"run","tsMs":at,
        "traceProfile":"production","category":"state","dimension":"core","importance":"key",
        "domain":"streaming-runtime-host","event":event,"sessionId":if event=="streamLogStarted" {None} else {Some("private-session")},"payload":payload})).unwrap();
    bytes.push(b'\n');
    bytes
}

#[test]
fn session_keeps_continuous_health_inline_anomalies_cleanup_and_restart_identity() {
    let root = tempfile::tempdir().unwrap();
    let mut files = SessionFiles::new(root.path().into(), "run".into()).unwrap();
    files
        .append(&row("streamLogStarted", 100, json!({})), 1)
        .unwrap();
    for sequence in 1..=60 {
        files
            .append(
                &row(
                    "browserPlaybackHealthObserved",
                    100 + sequence * 1000,
                    json!({"healthSequence":sequence}),
                ),
                sequence + 1,
            )
            .unwrap();
    }
    files
        .append(
            &row(
                "browserPlaybackAnomalyObserved",
                61_100,
                json!({"phase":"start"}),
            ),
            62,
        )
        .unwrap();
    files
        .append(
            &row(
                "executionCleanupObserved",
                61_200,
                json!({"cleanupState":"completed","producerStatus":"flushed"}),
            ),
            63,
        )
        .unwrap();
    files
        .append(
            &row("traceFlushObserved", 80_000, json!({"status":"flushed"})),
            64,
        )
        .unwrap();
    files.flush(true).unwrap();
    let records = files.records();
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].state, "completed");
    assert_eq!(records[0].ended_at_ms, 61_200);
    assert_eq!(records[0].dropped_rows, 0);
    let data = fs::read_to_string(files.root.join(&records[0].segments[0].file_name)).unwrap();
    let rows: Vec<Value> = data
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect();
    assert_eq!(
        rows.iter()
            .filter(|row| row["event"] == "browserPlaybackHealthObserved")
            .count(),
        60
    );
    assert!(rows
        .windows(2)
        .all(|rows| rows[1]["seq"].as_u64().unwrap() == rows[0]["seq"].as_u64().unwrap() + 1));
    drop(files);
    let restored = SessionFiles::new(root.path().into(), "next-run".into()).unwrap();
    assert_eq!(restored.records()[0].id, records[0].id);
    assert_eq!(restored.records()[0].trace_run_id, "run");
    assert_eq!(restored.records()[0].ended_at_ms, 61_200);
    assert_eq!(restored.records()[0].public()["available"], true);
}

#[test]
fn bounded_segments_keep_startup_and_recent_tail_and_evict_whole_old_sessions() {
    let root = tempfile::tempdir().unwrap();
    let mut files = SessionFiles::new(root.path().into(), "run".into()).unwrap();
    files.segment_bytes = 2048;
    files.max_segments = 3;
    files.max_total_bytes = 8192;
    files
        .append(&row("streamLogStarted", 100, json!({})), 1)
        .unwrap();
    for sequence in 1..=20 {
        files
            .append(
                &row(
                    "detail",
                    sequence * 1000,
                    json!({"sequence":sequence,"values":vec![12345;120]}),
                ),
                sequence + 1,
            )
            .unwrap();
    }
    files.flush(true).unwrap();
    let record = files.records()[0].clone();
    assert_eq!(record.segments.len(), 3);
    assert!(record.dropped_rows > 0);
    assert!(record.bytes() <= 6144);
    assert!(
        fs::read_to_string(files.root.join(&record.segments[0].file_name))
            .unwrap()
            .contains("streamLogStarted")
    );
    assert!(
        fs::read_to_string(files.root.join(&record.segments[2].file_name))
            .unwrap()
            .contains("\"sequence\":20")
    );
    let old_id = record.id;
    for sequence in 21..=31 {
        files
            .append(
                &row("streamLogStarted", sequence * 1000, json!({})),
                sequence,
            )
            .unwrap();
    }
    files.flush(true).unwrap();
    assert!(files.records().len() <= MAX_SESSIONS);
    assert!(
        files
            .records()
            .iter()
            .map(SessionRecord::bytes)
            .sum::<u64>()
            <= files.max_total_bytes
    );
    assert!(files.records().iter().all(|record| record.id != old_id));
    drop(files);
    let restored = SessionFiles::new(root.path().into(), "next-run".into()).unwrap();
    assert_eq!(restored.records()[0].state, "interrupted");
    let owned_files = fs::read_dir(&restored.root)
        .unwrap()
        .flatten()
        .filter(|entry| valid_file_name(&entry.file_name().to_string_lossy()))
        .count();
    assert_eq!(
        owned_files,
        restored
            .records()
            .iter()
            .map(|record| record.segments.len())
            .sum::<usize>()
    );
}

#[test]
fn missing_segments_are_reported_and_fallback_start_is_partial() {
    let root = tempfile::tempdir().unwrap();
    let mut files = SessionFiles::new(root.path().into(), "run".into()).unwrap();
    files.segment_bytes = 2048;
    files
        .append(
            &row(
                "playbackObservationManifest",
                100,
                json!({"reason":"start"}),
            ),
            1,
        )
        .unwrap();
    for sequence in 1..=4 {
        files
            .append(
                &row("detail", sequence * 1000, json!({"values":vec![12345;120]})),
                sequence + 1,
            )
            .unwrap();
    }
    files.flush(true).unwrap();
    assert!(!files.records()[0].start_observed);
    let removed = files.records()[0].segments[1].clone();
    fs::remove_file(files.root.join(removed.file_name)).unwrap();
    drop(files);
    let restored = SessionFiles::new(root.path().into(), "next-run".into()).unwrap();
    assert_eq!(restored.records()[0].dropped_rows, removed.rows);
    assert_eq!(restored.records()[0].public()["rangeTruncated"], true);
}

#[test]
fn flushed_segments_survive_missing_index_and_stale_sequence_metadata() {
    let root = tempfile::tempdir().unwrap();
    let mut files = SessionFiles::new(root.path().into(), "run".into()).unwrap();
    files
        .append(&row("streamLogStarted", 100, json!({})), 1)
        .unwrap();
    files.flush(true).unwrap();
    files
        .append(
            &row(
                "browserPlaybackHealthObserved",
                1100,
                json!({"healthSequence":1}),
            ),
            2,
        )
        .unwrap();
    files.flush(false).unwrap();
    let expected = files.records()[0].sequence;
    drop(files);
    let restored = SessionFiles::new(root.path().into(), "next-run".into()).unwrap();
    assert_eq!(restored.records()[0].sequence, expected);
    fs::remove_file(restored.root.join("index.json")).unwrap();
    drop(restored);
    let recovered = SessionFiles::new(root.path().into(), "next-run".into()).unwrap();
    assert_eq!(recovered.records()[0].sequence, expected);
    assert!(recovered.records()[0].start_observed);
    assert_eq!(recovered.records()[0].state, "interrupted");
}
