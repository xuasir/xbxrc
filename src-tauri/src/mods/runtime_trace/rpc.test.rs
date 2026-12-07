use super::*;
use crate::mods::runtime_trace::RuntimeTraceRecorder;
use std::sync::Arc;

#[test]
fn diagnostic_bundle_scope_validates_bulk_and_single_record_selection() {
    for params in [
        json!({}),
        json!({"allRecords":true}),
        json!({"issueId":"123-1"}),
        json!({"allRecords":false,"captureId":"123-2"}),
    ] {
        serde_json::from_value::<SaveBundleParams>(params)
            .unwrap()
            .validate()
            .unwrap();
    }
    for params in [
        json!({"allRecords":true,"issueId":"123-1"}),
        json!({"allRecords":true,"captureId":"123-2"}),
        json!({"allRecords":true,"sessionRecordId":"123-3"}),
        json!({"issueId":"123-1","captureId":"123-2"}),
    ] {
        assert!(serde_json::from_value::<SaveBundleParams>(params)
            .unwrap()
            .validate()
            .is_err());
    }
    assert!(serde_json::from_value::<SaveBundleParams>(json!({"allRecords":"true"})).is_err());
}

#[tokio::test]
async fn rpc_returns_real_admission_flush_and_export_results() {
    let recorder = Arc::new(RuntimeTraceRecorder::new_with_mode("production").unwrap());
    let result = handle_rpc("recordEvent", Some(json!({"event": "browserPlaybackHealthObserved", "sessionId": "session", "payload": {"healthSequence": 1, "frameSupply": {"receivedFps": 60}, "secret": "private"}})), recorder.clone()).await.unwrap();
    assert_eq!(result, json!({"accepted": true, "disposition": "enqueued"}));
    let policy = handle_rpc("getPolicy", None, recorder.clone())
        .await
        .unwrap();
    assert_eq!(policy["productionContractVersion"], 1);
    let flush = handle_rpc("flush", None, recorder.clone()).await.unwrap();
    assert_eq!(flush["status"], "flushed");
    assert!(flush["backend"]["writtenRows"].as_u64().unwrap() >= 2);
    let export = handle_rpc("exportBundle", None, recorder.clone())
        .await
        .unwrap();
    assert_eq!(export["manifest"]["flushStatus"], "flushed");
    assert!(export["manifest"]["rowCount"].as_u64().unwrap() >= 2);
    assert!(export["dataBase64"].as_str().is_some());
    recorder.apply_trace_mode("off").unwrap();
    let filtered = handle_rpc(
        "recordEvent",
        Some(json!({"event": "browserPlaybackHealthObserved", "payload": {}})),
        recorder.clone(),
    )
    .await
    .unwrap();
    assert_eq!(
        filtered,
        json!({"accepted": false, "disposition": "filtered"})
    );
    assert_eq!(
        handle_rpc("flush", None, recorder).await.unwrap()["status"],
        "off"
    );
}

#[tokio::test]
async fn rpc_reports_oversized_rows_and_rejects_invalid_arguments() {
    let recorder = Arc::new(RuntimeTraceRecorder::new_with_mode("production").unwrap());
    let oversized = handle_rpc("recordEvent", Some(json!({"event": "rendererFailed", "payload": {"values": vec![123456789u64; 10000]}, "dimension": "core", "importance": "essential"})), recorder.clone()).await.unwrap();
    assert_eq!(
        oversized,
        json!({"accepted": false, "disposition": "rowOversized"})
    );
    assert!(handle_rpc("recordEvent", None, recorder.clone())
        .await
        .is_err());
    assert!(handle_rpc("unknown", None, recorder).await.is_err());
}

#[tokio::test]
async fn batch_preserves_each_source_fact_and_returns_individual_admission() {
    let recorder = Arc::new(RuntimeTraceRecorder::new_with_mode("dev").unwrap());
    let records = json!([
        {"event":"inputFixture", "sessionId":"s", "payload":{"observedAtMs":16.667,"sequence":1,"runtimeGeneration":1}},
        {"event":"inputFixture", "sessionId":"s", "payload":{"observedAtMs":33.333,"sequence":2,"runtimeGeneration":2}}
    ]);
    let result = handle_rpc(
        "recordBatch",
        Some(json!({"records":records})),
        recorder.clone(),
    )
    .await
    .unwrap();
    assert_eq!(
        result["results"],
        json!([
            {"accepted":true,"disposition":"enqueued"}, {"accepted":true,"disposition":"enqueued"}
        ])
    );
    recorder.flush();
    let contents = std::fs::read_to_string(recorder.path().unwrap()).unwrap();
    let actual = contents
        .lines()
        .filter_map(|row| serde_json::from_str::<Value>(row).ok())
        .filter(|row| row["event"] == "inputFixture")
        .collect::<Vec<_>>();
    assert_eq!(actual.len(), 2);
    for (index, row) in actual.iter().enumerate() {
        assert_eq!(row["payload"], records[index]["payload"]);
        assert_eq!(row["sessionId"], "s");
    }
    assert!(actual[0]["seq"].as_u64().unwrap() < actual[1]["seq"].as_u64().unwrap());
    recorder.apply_trace_mode("off").unwrap();
    let result = handle_rpc("recordBatch", Some(json!({"records":records})), recorder)
        .await
        .unwrap();
    assert!(result["results"]
        .as_array()
        .unwrap()
        .iter()
        .all(|ack| ack["disposition"] == "filtered"));
}

#[tokio::test]
async fn batch_validates_all_arguments_before_recording_and_reports_partial_admission() {
    let recorder = Arc::new(RuntimeTraceRecorder::new_with_mode("dev").unwrap());
    for params in [
        json!({"records":[]}),
        json!({"records":vec![json!({"event":"fixture","payload":{}});17]}),
        json!({"records":[{"event":"fixture","payload":{}}, {"event":123}]}),
        json!({"records":[{"event":"fixture","payload":{"text":"x".repeat(65536)}}]}),
    ] {
        assert!(handle_rpc("recordBatch", Some(params), recorder.clone())
            .await
            .is_err());
    }
    recorder.flush();
    assert!(!std::fs::read_to_string(recorder.path().unwrap())
        .unwrap()
        .contains("\"event\":\"fixture\""));
    let result = handle_rpc(
        "recordBatch",
        Some(json!({"records":[
            {"event":"fixture","payload":{}},
            {"event":"fixture","payload":{"text":"x".repeat(65280)}}
        ]})),
        recorder,
    )
    .await
    .unwrap();
    assert_eq!(result["results"][0]["disposition"], "enqueued");
    assert_eq!(result["results"][1]["disposition"], "rowOversized");
}
