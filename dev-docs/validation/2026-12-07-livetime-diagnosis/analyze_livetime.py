from pathlib import Path
from collections import Counter
from datetime import datetime
from zoneinfo import ZoneInfo
import json
import math
import gzip

out = Path('dev-docs/validation/2026-12-07-livetime-diagnosis')
manifest = json.loads((out / 'analysis-manifest.json').read_text())
tmp = Path(manifest['temporaryRoot'])

def dist(values):
    v = sorted(float(x) for x in values if isinstance(x, (float, int)) and math.isfinite(x))
    n = len(v)
    if not n:
        return None
    def quantile(p):
        i = (n - 1) * p
        j = int(i)
        return round(v[j] + (v[min(j + 1, n - 1)] - v[j]) * (i - j), 3)
    return dict(n=n, min=v[0], p05=quantile(.05), p50=quantile(.5), p95=quantile(.95), p99=quantile(.99), max=v[-1])

metrics = ['receivedFps', 'decodeFps', 'videoPresentFps', 'callbackFps', 'rendererSubmitFps', 'callbackGapMs', 'submitAgeMs', 'videoPresentAgeMs', 'drawMs', 'uploadMs', 'gpuMs', 'rttMs', 'jitterMs', 'lossRatio']
facts = {'scope': {'uniqueRows': 0, 'rawAnomalySamples': 0, 'timedAnomalySamples': 0, 'uniqueAnomalySamples': 0, 'supplementalSamples': 0}, 'bundles': []}
for item in manifest['originals']:
    if 'id' not in item:
        continue
    bid = item['id']
    with gzip.open(out / bid / 'runtime-trace.jsonl.gz', 'rt', encoding='utf-8') as stream:
        rows = [json.loads(line) for line in stream if line.strip()]
    origins = [r['payload'].get('clock', {}).get('timeOriginMs') for r in rows if r['event'] == 'playbackObservationManifest']
    origin = next(x for x in origins if x)
    def wall(ms):
        return datetime.fromtimestamp((origin + ms) / 1000, ZoneInfo('Asia/Shanghai')).isoformat(timespec='milliseconds')
    samplemap = {}
    supplements = []
    for row in rows:
        if row['event'] != 'browserPlaybackAnomalySample':
            continue
        p = row['payload']
        if 'sampledAtMs' not in p:
            supplements.append({'seq': row['seq'], 'tsMs': row['tsMs'], **p})
            continue
        key = (p.get('peerGeneration'), p.get('videoGeneration'), p.get('rendererGeneration'), p.get('sampleId'))
        anchor = {'seq': row['seq'], 'phase': p['phase']}
        if key in samplemap:
            samplemap[key]['anchors'].append(anchor)
        else:
            samplemap[key] = {'anchors': [anchor], **p, 'sampleWallTime': wall(p['sampledAtMs'])}
    samples = sorted(samplemap.values(), key=lambda x: x['sampledAtMs'])
    raw = sum(r['event'] == 'browserPlaybackAnomalySample' for r in rows)
    b = {'id': bid, 'run': item['traceRunId'], 'rowCount': len(rows), 'rawAnomalySamples': raw, 'timedAnomalySamples': raw - len(supplements), 'uniqueAnomalySamples': len(samples), 'supplementalSamples': len(supplements), 'sampleStates': Counter(s['observationState'] for s in samples), 'metrics': {k: dist(s.get(k) for s in samples) for k in metrics}, 'anomalies': [], 'samples': samples, 'supplements': supplements}
    for r in rows:
        if r['event'] == 'browserPlaybackAnomalyObserved':
            b['anomalies'].append({'seq': r['seq'], 'wallTime': wall(r['payload']['observedAtMs']), **r['payload']})
    b['extrema'] = {k: [s for s in samples if s.get(k) == b['metrics'][k]['max']] for k in ['callbackGapMs', 'submitAgeMs', 'videoPresentAgeMs', 'rttMs'] if b['metrics'][k]}
    supplies = [r for r in rows if r['event'] == 'decodedFrameSupplyObserved']
    b['decodedSupply'] = {'samples': len(supplies), 'fields': {k: dist(r['payload']['decodedSupply'].get(k) for r in supplies) for k in ['deliveryBudgetMs', 'readWaitMaxMs', 'receiveIntervalMaxMs', 'pendingWaitMaxMs', 'transferMaxMs', 'ackRoundTripMaxMs', 'ackRoundTripP95Ms', 'consumeMaxMs']}, 'timing': {group: {k: dist(r['payload'].get('timing', {}).get(group, {}).get(k) for r in supplies) for k in ['p95Ms', 'p99Ms', 'maxMs']} for group in ['readToSubmit', 'receiveToSubmit']}, 'firstLast': [{'seq': r['seq'], **r['payload']['decodedSupply']} for r in ([supplies[0], supplies[-1]] if supplies else [])]}
    inputs = [r for r in rows if r['event'] == 'inputExecutionObserved']
    b['inputExecution'] = {'samples': len(inputs), 'handoffLastAge': dist(r['payload'].get('handoff', {}).get('lastAgeMs') for r in inputs), 'handoffHistoricMax': max([r['payload'].get('handoff', {}).get('maxAgeMs', 0) for r in inputs], default=0), 'maxBufferedAmount': max([r['payload'].get('bufferedAmount', 0) for r in inputs], default=0), 'maxPendingInputs': max([r['payload'].get('pendingInputs', 0) for r in inputs], default=0), 'feedbackFirstLast': [{'seq': r['seq'], **r['payload'].get('feedback', {})} for r in ([inputs[0], inputs[-1]] if inputs else [])], 'feedbackRetainedP95': dist(r['payload'].get('feedback', {}).get('sendAge', {}).get('p95Ms') for r in inputs)}
    manifests = [r for r in rows if r['event'] == 'playbackObservationManifest']
    b['manifest'] = {'count': len(manifests), 'sourceFpsEstimate': dist(r['payload']['capabilities'].get('observedSourceFps') for r in manifests), 'displayRefreshEstimates': Counter(str(r['payload']['configuration'].get('displayRefreshHz')) for r in manifests), 'visibility': Counter(r['payload'].get('visibility') for r in manifests), 'renderKinds': Counter(r['payload']['configuration'].get('rendererKind') for r in manifests), 'configurationFirst': manifests[0]['payload']['configuration'] if manifests else {}}
    b['sessionSummaries'] = [{'seq': r['seq'], 'tsMs': r['tsMs'], **r['payload']} for r in rows if r['event'] == 'playbackSessionSummary']
    for target, event in [('audioStates', 'audioPlaybackStateObserved'), ('bandwidthStates', 'bandwidthStateChanged'), ('inputUiHealth', 'inputUiHealthObserved')]:
        b[target] = [{'seq': r['seq'], 'tsMs': r['tsMs'], **r['payload']} for r in rows if r['event'] == event]
    facts['bundles'].append(b)
    for key in facts['scope']:
        facts['scope'][key] += b['rowCount'] if key == 'uniqueRows' else b[key]
(out / 'diagnostic-facts.json').write_text(json.dumps(facts, ensure_ascii=False, indent=2) + '\n')
print('SCOPE', facts['scope'])
