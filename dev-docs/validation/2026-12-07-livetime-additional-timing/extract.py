"""原gzip定向提取：反馈预计呈现代理、解码处理代理与观测来源切换。"""
import collections
import datetime
import gzip
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent
SOURCE = ROOT / 'dev-docs/validation/2026-12-07-livetime-diagnosis'


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def wall(ms):
    return datetime.datetime.fromtimestamp(ms / 1000, datetime.timezone(datetime.timedelta(hours=8))).isoformat(timespec='milliseconds')


windows = []
for label, path in zip('ABCDE', sorted(SOURCE.glob('*/runtime-trace.jsonl.gz'))):
    rows = [json.loads(line) for line in gzip.open(path, 'rt')]
    feedback = [row for row in rows if row['event'] == 'resolutionFeedbackObserved']
    values = [{
        'seq': row['seq'], 'writtenAt': wall(row['tsMs']),
        'frames': row['payload']['frameCount'],
        'rawFeedbackDeltaMs': row['payload']['rawFeedbackDeltaMs'],
        'proxyMeanMs': row['payload']['rawFeedbackDeltaMs'] / row['payload']['frameCount'],
        'processingMeanMs': row['payload']['processingDurationMs'],
        'processingSamples': row['payload']['processingSamples'],
        'decodeTimingSource': row['payload'].get('decodeTimingSource'),
    } for row in feedback if row['payload']['frameCount'] > 0]
    manifests = [row for row in rows if row['event'] == 'playbackObservationManifest']
    changes = collections.Counter()
    tracking = []
    last_source = None
    for row in manifests:
        p = row['payload']
        source = p['capabilities'].get('trackingSource')
        if source != last_source:
            tracking.append({'seq': row['seq'], 'manifestObservedAt': wall(p['clock']['wallTimeMs']), 'trackingSource': source, 'sourceFpsClock': p['capabilities'].get('sourceFpsClock'), 'observedSourceFps': p['capabilities'].get('observedSourceFps')})
            last_source = source
    for a, b in zip(manifests, manifests[1:]):
        x, y = a['payload'], b['payload']
        for section in ('configuration', 'capabilities'):
            for key in set(x.get(section, {})) | set(y.get(section, {})):
                if x.get(section, {}).get(key) != y.get(section, {}).get(key):
                    changes[section + '.' + key] += 1
    frames = sum(v['frames'] for v in values)
    samples = sum(v['processingSamples'] for v in values)
    windows.append({
        'label': label, 'id': path.parent.name, 'sourceSha256': sha(path),
        'rowCount': len(rows), 'feedbackRows': len(values), 'feedbackFrames': frames,
        'proxyWeightedMeanMs': sum(v['rawFeedbackDeltaMs'] for v in values) / frames,
        'processingWeightedMeanMs': sum(v['processingMeanMs'] * v['processingSamples'] for v in values) / samples,
        'proxySmallestWindow': min(values, key=lambda v: v['proxyMeanMs']),
        'proxyLargestWindow': max(values, key=lambda v: v['proxyMeanMs']),
        'decodeTimingSourceRetainedRows': sum(v['decodeTimingSource'] is not None for v in values),
        'feedback': values, 'manifestRows': len(manifests),
        'manifestChanges': dict(changes), 'trackingTransitions': tracking,
    })

result = {
    'qualification': 'selected feedback windows; receiveTime to expectedDisplayTime proxy via normalizeFrameFeedback, fallback and clamps apply; processingDuration is browser metadata; physical canvas present and per-frame covariance unavailable',
    'windows': windows,
    'sourceSha256': {p: sha(ROOT / p) for p in [
        'src/player/app/input/frame-feedback.ts', 'src/player/app/input/InputCore.ts',
        'src/player/app/media/PlaybackService.ts', 'src/streaming/runtime/browser-runtime-profile.ts',
        'src/streaming/runtime/browser-playback-trace.ts',
        'src/shared/diagnostics/production-trace-contract.json',
    ]},
    'temporaryPathsCreated': [],
}
(OUT / 'facts.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'rows': sum(w['rowCount'] for w in windows), 'feedbackRows': sum(w['feedbackRows'] for w in windows), 'feedbackFrames': sum(w['feedbackFrames'] for w in windows), 'windows': [{k: w[k] for k in ['label', 'proxyWeightedMeanMs', 'processingWeightedMeanMs']} for w in windows]}, ensure_ascii=False))
