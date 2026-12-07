"""复用原gzip，核验供给元组覆盖、GPU探针新鲜度及导出能力边界。"""
import gzip
import hashlib
import json
import zipfile
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path.cwd()
OUT = ROOT / 'dev-docs/validation/2026-12-07-livetime-supply-gpu-audit'
BASE = ROOT / 'dev-docs/validation/2026-12-07-livetime-diagnosis'
PREVIOUS = json.loads((ROOT / 'dev-docs/validation/2026-12-07-livetime-deep-diagnosis/offline-facts.json').read_text())

def wall(epoch):
    return datetime.fromtimestamp(epoch / 1000, ZoneInfo('Asia/Shanghai')).isoformat(timespec='milliseconds')

bundles = []
for file in sorted(BASE.glob('*/runtime-trace.jsonl.gz')):
    digest = hashlib.sha256(file.read_bytes()).hexdigest()
    assert digest == next(b['archivedGzipSha256'] for b in PREVIOUS['bundles'] if b['id'] == file.parent.name)
    rows = [json.loads(line) for line in gzip.open(file, 'rt')]
    origin = next(r['payload']['clock']['timeOriginMs'] for r in rows if r['event'] == 'playbackObservationManifest')
    manifest = json.loads((file.parent / 'manifest.json').read_text())
    media = {}
    tuples = {}
    fences = {}
    projections = []
    for r in rows:
        p = r['payload']
        if r['event'] != 'browserPlaybackAnomalySample':
            continue
        if 'sampledAtMs' in p:
            media.setdefault(p['sampleId'], dict(seq=r['seq'], **p, epochMs=origin+p['sampledAtMs']))
        if p.get('phase') == 'frameSupply':
            diag = p.get('decodedSupply', {}).get('diagnostics', {})
            anomaly = diag.get('lastAnomaly')
            latest = p.get('gpuTiming', {}).get('completion', {}).get('latest')
            if anomaly:
                times = anomaly['times']
                offset = anomaly['offsetMs']
                assert len(times) == 7 and all(t > 0 for t in times)
                # Reader时间属于Reader epoch；接收/处理/ACK发出时间属于Render epoch。
                item = dict(seq=r['seq'], sampleId=p['sampleId'], sequence=anomaly['sequence'],
                            startup=anomaly['startup'], reasons=anomaly['reasons'], taskState=diag['taskState'],
                            count=diag['count'], suppressed=diag['suppressed'], times=times,
                            offsetMs=offset, uncertaintyMs=anomaly['uncertaintyMs'],
                            readWaitMs=times[1]-times[0], pendingWaitMs=times[2]-times[1],
                            transferEstimateMs=times[3]-times[2]-offset,
                            consumeMs=times[4]-times[3], readToConsumeEstimateMs=times[4]-times[1]-offset,
                            ackDeliveryEstimateMs=times[6]-times[5]+offset,
                            readCompletedWall=wall(times[1]), sourceObservedEpochMs=origin+p['observedAtMs'])
                tuples.setdefault(anomaly['sequence'], item)
            if latest:
                fences.setdefault(latest['submittedAtMs'], dict(seq=r['seq'], **latest,
                                  insertionDelayMs=latest['insertedAtMs']-latest['submittedAtMs'],
                                  submittedEpochMs=origin+latest['submittedAtMs']))
            projections.append(dict(seq=r['seq'], sampleId=p['sampleId'], observedEpochMs=origin+p['observedAtMs'],
                                    completion=latest, anomaly=anomaly))
    severe = []
    for sample in media.values():
        if max(sample.get('callbackGapMs') or 0, sample.get('submitAgeMs') or 0, sample.get('videoPresentAgeMs') or 0) < 100:
            continue
        same = [p for p in projections if p['sampleId'] == sample['sampleId']]
        nearest = min(projections, key=lambda p: abs(p['observedEpochMs']-sample['epochMs'])) if projections else None
        selected = same[0] if same else nearest
        fence = selected['completion'] if selected else None
        anomaly = selected['anomaly'] if selected else None
        severe.append(dict(seq=sample['seq'], sampleId=sample['sampleId'], epochMs=sample['epochMs'], time=wall(sample['epochMs']),
                           callbackGapMs=sample.get('callbackGapMs'), submitAgeMs=sample.get('submitAgeMs'),
                           projectionSeq=selected['seq'] if selected else None, sameSampleProjection=bool(same),
                           projectionSkewMs=selected['observedEpochMs']-sample['epochMs'] if selected else None,
                           retainedAnomalyReadCompletedAgeMs=sample['epochMs']-anomaly['times'][1] if anomaly else None,
                           latestCompletedGpuObservationAgeMs=sample['epochMs']-(origin+fence['observedAtMs']) if fence else None,
                           latestCompletedGpuLowerBoundMs=fence['lowerBoundMs'] if fence else None,
                           qualification='retained/projection facts; exact severe frame tuple and contemporaneous GPU sample remain separately qualified'))
    supplies = [r['payload']['decodedSupply'] for r in rows if r['event'] == 'decodedFrameSupplyObserved']
    active_tuples = [t for t in tuples.values() if not t['startup']]
    health = [r for r in rows if r['event'] == 'browserPlaybackHealthObserved']
    captures = [r for r in rows if r['event'] == 'renderExecutionObserved' and 'captureReadback' in r['payload']]
    bundles.append(dict(id=file.parent.name, rows=len(rows), archivedGzipSha256=digest, tuples=list(tuples.values()),
                        severeSamples=severe, gpuFences=list(fences.values()),
                        activeTupleReadWaitMaxMs=max(t['readWaitMs'] for t in active_tuples),
                        activeTupleReadToConsumeMaxMs=max(t['readToConsumeEstimateMs'] for t in active_tuples),
                        retainedReadWaitMaxMs=max(s['readWaitMaxMs'] for s in supplies if 'readWaitMaxMs' in s),
                        retainedReceiveIntervalMaxMs=max(s['receiveIntervalMaxMs'] for s in supplies if 'receiveIntervalMaxMs' in s),
                        longTaskStates=sorted({t['taskState'] for t in tuples.values()}),
                        healthPoints=[dict(seq=r['seq'], sampleId=r['payload']['sampleId'], epochMs=origin+r['payload']['sampledAtMs'],
                                           jitterBufferMs=r['payload']['network'].get('jitterBufferMs'), decodeMs=r['payload']['recovery'].get('decodeMs')) for r in health],
                        captureCheckpoints=[dict(seq=r['seq'], observedEpochMs=origin+r['payload']['execution']['observedAtMs'],
                                                 observedWall=wall(origin+r['payload']['execution']['observedAtMs']), **r['payload']['captureReadback']) for r in captures],
                        sourceBuild=manifest['sourceBuild']))

inventory = []
for file in sorted(Path('/Users/guo.xu/Downloads/livetime').glob('*.zip')):
    with zipfile.ZipFile(file) as archive:
        names = archive.namelist()
        assert set(names) == {'runtime-trace.jsonl', 'manifest.json', 'config-snapshot.json', 'summary.md'}
        inventory.append(dict(file=file.name, sha256=hashlib.sha256(file.read_bytes()).hexdigest(), members=names))

assert sum(b['rows'] for b in bundles) == 1316
assert sum(len(b['tuples']) for b in bundles) == 35
assert sum(len(b['gpuFences']) for b in bundles) == 34
assert all(b['longTaskStates'] == ['unavailable'] for b in bundles)
assert max(t['readWaitMs'] for b in bundles for t in b['tuples'] if not t['startup']) < 75
result = dict(status='PASS', qualification='historical partial-window evidence; sampled tuples and rolling maxima have distinct coverage',
              bundles=bundles, zipInventory=inventory, temporaryPathsCreated=[])
(OUT/'facts.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
print(json.dumps(dict(status=result['status'], rows=1316, tuples=35, activeTuples=34, fences=34,
                      perWindow=[{k:b[k] for k in ['id','activeTupleReadWaitMaxMs','retainedReadWaitMaxMs','retainedReceiveIntervalMaxMs','longTaskStates']} for b in bundles]), ensure_ascii=False))
