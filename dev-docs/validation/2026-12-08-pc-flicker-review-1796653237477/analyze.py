"""从保留的生产证据提取闪烁排查事实；运行一次，输出 facts.json。"""
import collections
import gzip
import hashlib
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
raw = gzip.decompress(path.read_bytes()) if path.suffix == ".gz" else path.read_bytes()
rows = [json.loads(line) for line in raw.splitlines() if line]
events = collections.Counter(row["event"] for row in rows)
health = [row for row in rows if row["event"] == "browserPlaybackHealthObserved"]
supply = [row for row in rows if row["event"] == "decodedFrameSupplyObserved"]
execution = [row for row in rows if row["event"] == "renderExecutionObserved"]
checkpoints = [row for row in rows if row["event"] == "playbackSessionSummary"]
manifests = [row for row in rows if row["event"] == "playbackObservationManifest"]


def maximum(group, keys):
    values = []
    for row in group:
        value = row["payload"]
        for key in keys:
            value = value.get(key) if isinstance(value, dict) else None
        if isinstance(value, (float, int)):
            values.append({"seq": row["seq"], "tsMs": row["tsMs"], "value": value})
    return max(values, key=lambda item: item["value"]) if values else None


frames = {}
gpu = []
for row in rows:
    payload = row["payload"]
    diagnostics = payload.get("decodedSupply", {}).get("diagnostics", {})
    frame = diagnostics.get("lastAnomaly", {})
    if frame.get("times"):
        frames[tuple(frame["times"])] = {
            "seq": row["seq"], "tsMs": row["tsMs"], **frame,
            "mainThread": diagnostics.get("mainThread", {}),
        }
    timing = payload.get("renderer", {}).get("gpuTiming", payload.get("gpuTiming", {}))
    completion = timing.get("completion", {}).get("latest", {})
    if completion:
        gpu.append({"seq": row["seq"], "tsMs": row["tsMs"], **completion})

before, after = checkpoints[0]["payload"], checkpoints[-1]["payload"]
seconds = (after["durationMs"] - before["durationMs"]) / 1000
rates = {
    key: round((after["totals"][key] - before["totals"][key]) / seconds, 3)
    for key in ["received", "decoded", "rendererSubmit", "callbacks", "videoPresent", "read"]
}
facts = {
    "traceSha256": hashlib.sha256(raw).hexdigest(),
    "rowCount": len(rows), "events": dict(events),
    "profile": dict(collections.Counter(row.get("traceProfile") for row in rows)),
    "archiveRangeMs": [rows[0]["tsMs"], rows[-1]["tsMs"]],
    "rawTimestampRangeMs": [min(row["tsMs"] for row in rows), max(row["tsMs"] for row in rows)],
    "manifests": [{"seq": r["seq"], "tsMs": r["tsMs"], "configuration": r["payload"]["configuration"], "capabilities": r["payload"]["capabilities"]} for r in manifests],
    "health": {
        "rows": len(health), "lastSequence": health[-1]["payload"]["healthSequence"],
        "missingSequences": health[-1]["payload"]["healthSequence"] - len(health),
        "traceCounters": health[-1]["payload"]["trace"],
        "rttMaxMs": maximum(health, ["network", "rttMs"]),
        "jitterMaxMs": maximum(health, ["network", "jitterMs"]),
        "videoJitterBufferMaxMs": maximum(health, ["network", "jitterBufferMs"]),
        "submitAgeMaxMs": maximum(health, ["renderer", "maxSubmitAgeMs"]),
        "callbackIntervalMaxMs": maximum(health, ["frameSupply", "maxCallbackIntervalMs"]),
    },
    "checkpointRates": {"fromSeq": checkpoints[0]["seq"], "toSeq": checkpoints[-1]["seq"], "elapsedSeconds": seconds, "fps": rates, "scope": "checkpoint cumulative counter differences; includes the observed freeze"},
    "lastCheckpointTotals": after["totals"],
    "rendererExecution": {
        "rows": len(execution), "last": execution[-1]["payload"],
        "modes": sorted({r["payload"]["execution"]["mode"] for r in execution}),
        "epochs": sorted({r["payload"]["execution"]["renderEpoch"] for r in execution}),
    },
    "supply": {
        "rows": len(supply), "last": supply[-1]["payload"],
        "sequenceRegressions": [[a["seq"], b["seq"]] for a, b in zip(supply, supply[1:]) if a["payload"]["decodedSupply"].get("lastSequence", 0) > b["payload"]["decodedSupply"].get("lastSequence", 0)],
        "readToSubmitMaxMs": maximum(supply, ["timing", "readToSubmit", "maxMs"]),
        "receiveToSubmitMaxMs": maximum(supply, ["timing", "receiveToSubmit", "maxMs"]),
        "transferMaxMs": maximum(supply, ["decodedSupply", "transferMaxMs"]),
        "receiveIntervalMaxMs": maximum(supply, ["decodedSupply", "receiveIntervalMaxMs"]),
    },
    "gpuCompletion": {"maxLowerBound": max(gpu, key=lambda x: x.get("lowerBoundMs", 0)), "maxUpperBound": max(gpu, key=lambda x: x.get("upperBoundMs", 0)), "scope": "retained asynchronous completion bounds; repeated samples and rounded publication; physical scanout unavailable"},
    "frameTuplePeaks": sorted([x for x in frames.values() if not x.get("startup")], key=lambda x: x.get("severityMs", 0), reverse=True)[:8],
    "freezeHealthRows": [r for r in health if r["payload"].get("frameSupply", {}).get("delta", {}).get("freezeCount", 0) > 0],
    "firstUpload": [r for r in rows if r["event"] == "rendererFirstUploadObserved"],
    "renderActions": [r for r in rows if r["event"] == "renderLocalActionPlanned"],
    "userObservation": {"symptom": "整幅画面像从另一帧跳到当前帧，全局随机分布的花屏或画面异常", "frequency": "出现频率很高", "comparison": "感觉此前频率较低", "onset": "具体开始时间记不清", "compatibility": "ZIP导出之后开启渲染兜底，闪烁消失", "evidenceScope": "用户实机观察；ZIP内全程WebGL2"},
}
print(json.dumps(facts, ensure_ascii=False, indent=2))
