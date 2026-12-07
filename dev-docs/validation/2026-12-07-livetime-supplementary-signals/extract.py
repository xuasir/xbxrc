"""复用五窗原gzip，提取反馈、诊断成本、资源、控制面与配置的附加事实。"""
import gzip
import hashlib
import json
from pathlib import Path

ROOT = Path.cwd()
OUT = ROOT / "dev-docs/validation/2026-12-07-livetime-supplementary-signals"
BASE = ROOT / "dev-docs/validation/2026-12-07-livetime-diagnosis"
PREVIOUS = json.loads((ROOT / "dev-docs/validation/2026-12-07-livetime-deep-diagnosis/offline-facts.json").read_text())

facts = []
for path in sorted(BASE.glob("*/runtime-trace.jsonl.gz")):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    assert digest == next(item["archivedGzipSha256"] for item in PREVIOUS["bundles"] if item["id"] == path.parent.name)
    rows = [json.loads(line) for line in gzip.open(path, "rt")]
    select = lambda event: [row for row in rows if row["event"] == event]
    inputs = select("inputExecutionObserved")
    renders = select("renderExecutionObserved")
    manifests = select("playbackObservationManifest")
    control = select("sessionControlStateObserved")
    first, last = inputs[0], inputs[-1]
    fa, fb = first["payload"]["feedback"], last["payload"]["feedback"]
    assert first["payload"]["channelGeneration"] == last["payload"]["channelGeneration"]
    sent_delta = fb["sentFrames"] - fa["sentFrames"]
    misses_delta = fb["deadlineMisses"] - fa["deadlineMisses"]
    ra, rb = renders[0]["payload"]["execution"], renders[-1]["payload"]["execution"]
    assert ra["scope"] == rb["scope"] and ra["renderEpoch"] == rb["renderEpoch"]
    elapsed_s = (rb["observedAtMs"] - ra["observedAtMs"]) / 1000
    configs = {json.dumps(row["payload"]["configuration"], sort_keys=True) for row in manifests}
    source_fps = [row["payload"]["capabilities"]["observedSourceFps"] for row in manifests if isinstance(row["payload"].get("capabilities", {}).get("observedSourceFps"), (int, float))]
    ui = select("inputUiHealthObserved")
    capture = select("diagnosticCaptureStarted") + select("diagnosticCaptureStopped")
    facts.append({
        "id": path.parent.name, "archivedGzipSha256": digest, "rows": len(rows),
        "feedback": {"firstSeq": first["seq"], "lastSeq": last["seq"], "sent": fb["sentFrames"], "deadlineMisses": fb["deadlineMisses"], "cumulativeMissRatio": fb["deadlineMisses"] / fb["sentFrames"], "sentDelta": sent_delta, "missesDelta": misses_delta, "intervalMissRatio": misses_delta / sent_delta, "retainedP95RangeMs": [min(row["payload"]["feedback"]["sendAge"]["p95Ms"] for row in inputs), max(row["payload"]["feedback"]["sendAge"]["p95Ms"] for row in inputs)], "historicalMaxMs": fb["sendAge"]["maxObservedMs"], "expiredFrames": fb["expiredFrames"], "overflowFrames": fb["overflowFrames"], "qualification": "processed-video-feedback enqueue to send; controller sample timing is separate"},
        "input": {"samples": len(inputs), "maxHandoffLastAgeMs": max(row["payload"]["handoff"]["lastAgeMs"] for row in inputs), "maxPendingInputs": max(row["payload"]["pendingInputs"] for row in inputs), "maxBufferedAmountBytes": max(row["payload"]["bufferedAmount"] for row in inputs), "channelStates": sorted({row["payload"]["readyState"] for row in inputs}), "uiSamples": len(ui), "uiMaxFailureCount": max([row["payload"].get("failureCount", 0) for row in ui] or [0])},
        "renderObservation": {"firstSeq": renders[0]["seq"], "lastSeq": renders[-1]["seq"], "samples": len(renders), "elapsedSeconds": elapsed_s, "snapshotsHz": (rb["observation"]["snapshots"] - ra["observation"]["snapshots"]) / elapsed_s, "aggregateHz": (rb["observation"]["aggregateCount"] - ra["observation"]["aggregateCount"]) / elapsed_s, "collectCpuMsPerSecond": (rb["observation"]["cpuTotalMs"] - ra["observation"]["cpuTotalMs"]) / elapsed_s, "metadataBytesPerSecond": (rb["controlBytesReceived"] - ra["controlBytesReceived"]) / elapsed_s, "qualification": "same-scope counter differences; collect time excludes postMessage and Main processing"},
        "resources": {"gpuObjects": sorted({row["payload"]["gpuObjects"] for row in renders}), "heldFrames": sorted({row["payload"]["execution"]["link"]["heldFrames"] for row in renders}), "frameRequests": sorted({row["payload"]["frameRequests"] for row in renders}), "rejectedFrameMaximum": max(row["payload"]["execution"]["link"]["rejectedFrames"] for row in renders), "captureReadback": [dict(seq=row["seq"], **row["payload"]["captureReadback"]) for row in renders if "captureReadback" in row["payload"]][:1]},
        "control": {"samples": len(control), "pollFailuresMaximum": max([row["payload"]["pollFailures"] for row in control] or [0]), "playerStates": sorted({row["payload"]["playerState"] for row in control}), "phases": sorted({row["payload"]["phase"] for row in control}), "remoteStates": sorted({row["payload"]["streamState"] for row in control}), "qualification": "available control-plane observations; durationMs is cumulative polling wall time"},
        "configuration": {"samples": len(manifests), "distinctConfigurations": len(configs), "configuration": json.loads(next(iter(configs))), "sourceFpsEstimateRange": [min(source_fps), max(source_fps)], "qualification": "runtime configuration; source FPS and refresh are estimators"},
        "audio": [dict(seq=row["seq"], **row["payload"]) for row in select("audioPlaybackStateObserved")],
        "capture": [dict(seq=row["seq"], event=row["event"], **row["payload"]) for row in capture],
    })

assert sum(item["rows"] for item in facts) == 1316
assert sum(item["input"]["samples"] for item in facts) == 176
assert sum(item["renderObservation"]["samples"] for item in facts) == 177
assert facts[0]["feedback"]["deadlineMisses"] == 2651
assert facts[0]["feedback"]["missesDelta"] == 16
assert all(item["configuration"]["distinctConfigurations"] == 1 for item in facts)
assert all(item["resources"]["gpuObjects"] == [2] and item["resources"]["heldFrames"] == [1] for item in facts)
sources = ["src/player/app/input/InputCore.ts", "src/player/app/input/input-worker-runtime.ts", "src/player/infra/render/render-worker-runtime.ts", "src-tauri/src/mods/streaming/runtime_state.rs", "crates/xbox-streaming/src/session/flow.rs"]
result = {"status": "PASS", "qualification": "historical partial-window evidence; no new physical run", "bundles": facts, "sourceSha256": {path: hashlib.sha256((ROOT / path).read_bytes()).hexdigest() for path in sources}, "temporaryPathsCreated": []}
(OUT / "facts.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({"status": result["status"], "inputSamples": 176, "renderSamples": 177, "feedbackIntervalMissesA": 16, "feedbackIntervalSentA": facts[0]["feedback"]["sentDelta"]}, ensure_ascii=False))
