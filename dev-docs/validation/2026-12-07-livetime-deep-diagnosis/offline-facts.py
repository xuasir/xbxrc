"""直接复用前轮 gzip；原始数值和时钟资格分别归档。"""
from collections import Counter
from datetime import datetime
from hashlib import sha256
from pathlib import Path
from zoneinfo import ZoneInfo
import gzip
import json

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / "dev-docs/validation/2026-12-07-livetime-diagnosis"
OUTPUT = Path(__file__).resolve().parent
IDS = ["1796570346986", "1796571320277", "1796571464503", "1796571929237", "1796572335639"]
ANCHORS = {IDS[0]: [37], IDS[1]: [344, 345], IDS[2]: [27, 30], IDS[3]: [33, 35, 40], IDS[4]: [30, 32, 34, 44]}
SOURCE_FILES = [
    "src/player/infra/render/frame-pacer.ts",
    "src/player/infra/render/frame-delivery-budget.ts",
    "src/player/infra/render/decoded-frame-observer.ts",
    "src/player/infra/render/decoded-video-frame-worker-source.ts",
    "src/player/infra/render/render-direct-reader.ts",
    "src/player/infra/render/render-worker-frame-source.ts",
    "src/player/infra/render/render-worker-host.ts",
    "src/player/infra/render/render-worker-runtime.ts",
    "src/player/infra/render/render-observation.ts",
    "src/player/infra/render/webgl-frame-processor.ts",
    "src/player/infra/render/gpu-completion-probe.ts",
    "src/player/infra/render/gpu-frame-timer.ts",
    "src/player/app/stats/renderer-submit-age.ts",
    "src/player/app/stats/StatsService.ts",
    "src/player/app/stats/browser-stats.ts",
    "src/shared/gamepad/browser-backend.ts",
    "src/navigation/core/input-trace.ts",
    "src/streaming/runtime/browser-render-health.ts",
    "src/streaming/runtime/browser-policy-evidence.ts",
    "src/streaming/runtime/browser-runtime-profile.ts",
    "src/streaming/runtime/browser-runtime.ts",
    "src/streaming/runtime/browser-playback-trace.ts",
    "src/streaming/runtime/browser-runtime-trace.ts",
    "src/streaming/runtime/playback-health.ts",
]


def compact_row(row, origin):
    p = row["payload"]
    at = p.get("sampledAtMs", p.get("observedAtMs"))
    return {"seq": row["seq"], "event": row["event"], "sampleWallTime": wall(origin + at), **p}


def wall(epoch):
    return datetime.fromtimestamp(epoch / 1000, ZoneInfo("Asia/Shanghai")).isoformat(timespec="milliseconds")


facts = {"qualification": "selected anomaly windows; distributions describe retained samples", "bundles": []}
for bid in IDS:
    file = SOURCE / bid / "runtime-trace.jsonl.gz"
    rows = [json.loads(line) for line in gzip.open(file, "rt", encoding="utf-8") if line.strip()]
    origin = next(r["payload"]["clock"]["timeOriginMs"] for r in rows if r["event"] == "playbackObservationManifest")
    samples = [r for r in rows if r["event"] == "browserPlaybackAnomalySample" and "sampledAtMs" in r["payload"]]
    fences = {}
    main = []
    for r in rows:
        p = r["payload"]
        fence = p.get("gpuTiming", {}).get("completion", {}).get("latest")
        if fence:
            key = (r["traceRunId"], p.get("rendererGeneration"), fence["submittedAtMs"])
            if key not in fences:
                fences[key] = {"seq": r["seq"], "submitWallTime": wall(origin + fence["submittedAtMs"]), **fence,
                               "insertDelayMs": fence["insertedAtMs"] - fence["submittedAtMs"]}
        if r["event"] == "inputUiHealthObserved" and p.get("sampleAgeMs") is not None:
            end = p["observedAtMs"] - p["sampleAgeMs"]
            main.append({"seq": r["seq"], "sampleEndAtMs": end, "sampleEndWallTime": wall(origin + end),
                         "observedAtMs": p["observedAtMs"], "sampleAgeMs": p["sampleAgeMs"],
                         "pollingHz": p.get("pollingHz"), "pollGap": p.get("pollGap"),
                         "qualification": "rounded summary endpoint; retained gap window start/count sequence unavailable"})
    ranges = {}
    for key in ["rttMs", "jitterMs", "lossRatio", "submitAgeMs", "callbackGapMs", "rendererSubmitFps", "decodeFps"]:
        values = sorted(r["payload"][key] for r in samples if key in r["payload"])
        ranges[key] = {"count": len(values), "min": values[0], "max": values[-1], "nonzero": sum(v != 0 for v in values)}
    supplies = [r for r in rows if r["event"] == "decodedFrameSupplyObserved"]
    critical = [compact_row(r, origin) for r in samples if r["seq"] in ANCHORS[bid]]
    facts["bundles"].append({
        "id": bid, "rows": len(rows), "mediaSamples": len(samples), "timeOriginMs": origin,
        "archivedGzipSha256": sha256(file.read_bytes()).hexdigest(), "ranges": ranges,
        "criticalSamples": critical, "gpuFences": list(fences.values()), "mainSampling": main,
        "deliveryBudgetCounts": dict(Counter(str(r["payload"]["decodedSupply"].get("deliveryBudgetMs")) for r in supplies)),
        "lossPositiveSamples": [compact_row(r, origin) for r in samples if r["payload"].get("lossRatio", 0) > 0.0001],
        "renderRecommendations": [compact_row(r, origin) for r in rows if r["event"] == "renderLocalActionPlanned"],
    })

facts["totals"] = {
    "rows": sum(b["rows"] for b in facts["bundles"]),
    "mediaSamples": sum(b["mediaSamples"] for b in facts["bundles"]),
    "uniqueGpuFences": sum(len(b["gpuFences"]) for b in facts["bundles"]),
    "gpuLowerBoundOver29Ms": sum(c["lowerBoundMs"] > 29 for b in facts["bundles"] for c in b["gpuFences"]),
    "deliveryBudgetSamples": sum(sum(b["deliveryBudgetCounts"].values()) for b in facts["bundles"]),
}
facts["corrections"] = {
    "loss": "A max=0.0001; B/D/E=0; C max=0.0489 (4.89%) and 20 positive samples; prior all-window statement superseded",
    "BsampleIdentity": "seq344=1:3374 at 23:34:18.497; seq345=1:3375 at 23:34:18.744",
    "CsampleIdentity": "seq27=3:27; seq30=3:28",
    "mainEligibility": "B seq348 summary ends at 23:34:17.757; B seq359 ends at 23:34:18.770; each retained window start missing",
    "submitAge": "fresh Worker producer age; >250ms stale producer falls back to Main; compact anomaly omits exact age-observation clock",
}
facts["sourceSha256"] = {name: sha256((ROOT / name).read_bytes()).hexdigest() for name in SOURCE_FILES}
facts["externalChangeSha256"] = {name: sha256((ROOT / name).read_bytes()).hexdigest() for name in [
    "src/pages/Stream.vue", "src/pages/stream/stream-experience-ui.test.ts",
]}
(OUTPUT / "offline-facts.json").write_text(json.dumps(facts, ensure_ascii=False, indent=2) + "\n")
print(json.dumps({"totals": facts["totals"], "lossMaxima": {b["id"]: b["ranges"]["lossRatio"]["max"] for b in facts["bundles"]}}, ensure_ascii=False))
