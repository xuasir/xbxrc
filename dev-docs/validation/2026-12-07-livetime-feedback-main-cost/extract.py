"""只读原gzip；按源观察时钟配对累计反馈超期与媒体观察窗。"""
import gzip
import hashlib
import json
from datetime import datetime, timezone, timedelta
from pathlib import Path

ROOT = Path.cwd()
OUT = ROOT / 'dev-docs/validation/2026-12-07-livetime-feedback-main-cost'
BASE = ROOT / 'dev-docs/validation/2026-12-07-livetime-diagnosis'
PREVIOUS = json.loads((ROOT / 'dev-docs/validation/2026-12-07-livetime-supplementary-signals/facts.json').read_text())

def local(epoch):
    return datetime.fromtimestamp(epoch / 1000, timezone(timedelta(hours=8))).isoformat(timespec='milliseconds')

bundles = []
for path in sorted(BASE.glob('*/runtime-trace.jsonl.gz')):
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    assert digest == next(item['archivedGzipSha256'] for item in PREVIOUS['bundles'] if item['id'] == path.parent.name)
    rows = [json.loads(line) for line in gzip.open(path, 'rt')]
    inputs = [row for row in rows if row['event'] == 'inputExecutionObserved']
    manifests = [row for row in rows if row['event'] == 'playbackObservationManifest']
    origins = {row['payload']['clock']['timeOriginMs'] for row in manifests}
    assert len(origins) == 1
    origin = next(iter(origins))
    samples = {}
    for row in rows:
        p = row['payload']
        if row['event'] == 'browserPlaybackAnomalySample' and p.get('sampledAtMs') is not None:
            key = p['sampleId']
            assert key not in samples or samples[key]['sampledAtMs'] == p['sampledAtMs']
            samples.setdefault(key, dict(seq=row['seq'], **p, epochMs=origin + p['sampledAtMs']))
    severe = [p for p in samples.values() if max(p.get('callbackGapMs') or 0, p.get('submitAgeMs') or 0, p.get('videoPresentAgeMs') or 0) >= 100]
    intervals = []
    for a, b in zip(inputs, inputs[1:]):
        pa, pb = a['payload'], b['payload']
        assert pa['channelGeneration'] == pb['channelGeneration']
        assert pb['feedback']['sentFrames'] >= pa['feedback']['sentFrames']
        assert pb['feedback']['deadlineMisses'] >= pa['feedback']['deadlineMisses']
        # raw Worker epoch + Main-minus-Worker offset；root tsMs为落盘时间。
        start = pa['observedAtEpochMs'] + pa['clock']['offsetMs']
        end = pb['observedAtEpochMs'] + pb['clock']['offsetMs']
        media = [p for p in samples.values() if start < p['epochMs'] <= end]
        sent = pb['feedback']['sentFrames'] - pa['feedback']['sentFrames']
        misses = pb['feedback']['deadlineMisses'] - pa['feedback']['deadlineMisses']
        intervals.append(dict(firstSeq=a['seq'], lastSeq=b['seq'], inputEpochs=[pa['inputEpoch'],pb['inputEpoch']], startEpochMs=start, endEpochMs=end,
                              start=local(start), end=local(end), elapsedMs=end-start,
                              clockUncertaintyMs=max(pa['clock']['uncertaintyMs'], pb['clock']['uncertaintyMs']),
                              sentDelta=sent, missDelta=misses, missRatio=misses/sent if sent else None,
                              mediaSeqs=[p['seq'] for p in media], severeSeqs=[p['seq'] for p in media if p in severe],
                              maxCallbackGapMs=max([p.get('callbackGapMs') or 0 for p in media] or [0]),
                              maxSubmitAgeMs=max([p.get('submitAgeMs') or 0 for p in media] or [0]),
                              maxVideoPresentAgeMs=max([p.get('videoPresentAgeMs') or 0 for p in media] or [0])))
    first = inputs[0]['payload']
    first_epoch = first['observedAtEpochMs'] + first['clock']['offsetMs']
    costs = []
    renders = [row for row in rows if row['event'] == 'renderExecutionObserved']
    for a, b in zip(renders, renders[1:]):
        x, y = a['payload']['execution'], b['payload']['execution']
        assert (x['scope'], x['renderEpoch']) == (y['scope'], y['renderEpoch'])
        elapsed = y['observedAtMs'] - x['observedAtMs']
        n = y['observation']['snapshots'] - x['observation']['snapshots']
        cpu = y['observation']['cpuTotalMs'] - x['observation']['cpuTotalMs']
        costs.append(dict(firstSeq=a['seq'], lastSeq=b['seq'], elapsedMs=elapsed, snapshots=n,
                          collectTotalMs=cpu, collectMeanMs=cpu/n if n else None,
                          metadataBytes=y['controlBytesReceived']-x['controlBytesReceived']))
    bundles.append(dict(id=path.parent.name, archivedGzipSha256=digest, rows=len(rows),
                        mediaSampleCount=len(samples), inputCount=len(inputs), intervals=intervals,
                        severeMedia=[dict(seq=p['seq'], sampleId=p['sampleId'], epochMs=p['epochMs'], time=local(p['epochMs']),
                                          callbackGapMs=p.get('callbackGapMs'), submitAgeMs=p.get('submitAgeMs'),
                                          rttMs=p.get('rttMs'), lossRatio=p.get('lossRatio'),
                                          relation='before-first-feedback-observation' if p['epochMs'] < first_epoch else 'within-or-after-feedback-observations') for p in severe],
                        inputClockOffsetsMs=sorted({p['payload']['clock']['offsetMs'] for p in inputs}),
                        collectIntervals=costs,
                        snapshotAgeMaxMs=max(row['payload']['execution']['snapshotAgeMs'] for row in renders)))

assert sum(item['rows'] for item in bundles) == 1316
assert sum(item['inputCount'] for item in bundles) == 176
assert sum(i['missDelta'] for i in bundles[0]['intervals']) == 16
assert sum(i['sentDelta'] for i in bundles[0]['intervals']) == 530
result = dict(status='PASS', qualification='partial historical windows; cumulative intervals locate observations, per-feedback causal ordering remains unobserved', bundles=bundles, temporaryPathsCreated=[])
(OUT / 'timeline.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
for b in bundles:
    print(json.dumps(dict(id=b['id'], severe=b['severeMedia'], feedbackIntervals=[{k:i[k] for k in ['firstSeq','lastSeq','start','end','sentDelta','missDelta','severeSeqs','maxCallbackGapMs','maxSubmitAgeMs']} for i in b['intervals']] if b==bundles[0] else [], maxSnapshotAgeMs=b['snapshotAgeMaxMs']),ensure_ascii=False))
