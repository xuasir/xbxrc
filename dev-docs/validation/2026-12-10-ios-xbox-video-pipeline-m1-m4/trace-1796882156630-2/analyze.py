import collections, datetime, hashlib, json, sys
from pathlib import Path

source = Path(sys.argv[1])
rows = [json.loads(line) for line in source.read_text().splitlines()]
by_event = collections.defaultdict(list)
for row in rows:
    by_event[row['event']].append(row)
displays, rtc = by_event['displayHealthSnapshot'], by_event['rtcHealthSnapshot']
final_display, final_rtc = displays[-1]['payload'], rtc[-1]['payload']
last_bad_end, previous_freeze = 0, 0
for row in rtc:
    p = row['payload']
    window, freeze = p.get('sampleWindowMs') or 0, p.get('freezeCount') or 0
    fps = (p.get('framesDecodedDelta') or 0) / (window / 1000) if window else 0
    if window > 0 and (fps < 25 or freeze > previous_freeze):
        last_bad_end = p['sampledAtMonotonicMs']
    previous_freeze = freeze

def steady(row):
    p = row['payload']
    return (p.get('windowStartMonotonicMs') or 0) >= last_bad_end and (p.get('sampleWindowMs') or 0) > 0 and p.get('counterReset') is False
steady_display, steady_rtc = [r for r in displays if steady(r)], [r for r in rtc if steady(r)]
seconds = sum(r['payload']['sampleWindowMs'] for r in steady_display) / 1000
counts = {key: sum(r['payload'].get(key) or 0 for r in steady_display) for key in ['submitCountDelta', 'presentCountDelta', 'drawablePresentCountDelta', 'displayedFrameDelta']}
decoded = sum(r['payload'].get('framesDecodedDelta') or 0 for r in steady_rtc)
supply = [r for r in displays if r['payload'].get('videoPipeline', {}).get('transportFPS', 0) > 0]
fg = final_display['frameInterpolation']
quality_transitions, last_quality = [], None
for row in supply:
    level = row['payload']['videoPipeline']['qualityLevel']
    if level != last_quality:
        quality_transitions.append({'seq': row['seq'], 'atMonotonicMs': row['payload']['sampledAtMonotonicMs'], 'level': level})
    last_quality = level
first_baseline = next(r for r in supply if r['payload']['videoPipeline']['baselineSampleCount'] >= 8)
post_baseline = [r for r in supply if r['seq'] >= first_baseline['seq']]
post_baseline_zero = [r for r in post_baseline if r['payload']['videoPipeline']['actualRefreshHz'] == 0]
v = final_display['videoPipeline']
half = v['additionalHoldMs']
admission_cap = v['baselineAgeMs'] + half
necessary = half + v['criticalPathMs'] + 1
base_rtc = next(r for r in rtc if r['payload'].get('sampledAtMonotonicMs', 0) >= last_bad_end)['payload']
positive_lost = sum(max(0, r['payload'].get('packetsLostDelta') or 0) for r in steady_rtc)
negative_lost = sum(min(0, r['payload'].get('packetsLostDelta') or 0) for r in steady_rtc)
input_snapshot = by_event['inputQueueSnapshot'][-1]['payload']
analysis = {
    'source': str(source), 'sourceSHA256': hashlib.sha256(source.read_bytes()).hexdigest(),
    'scope': {'rows': len(rows), 'sessionCount': len({r['sessionId'] for r in rows}), 'sequenceRange': [rows[0]['seq'], rows[-1]['seq']], 'timeRangeTsMs': [rows[0]['tsMs'], rows[-1]['tsMs']], 'profileCounts': dict(collections.Counter(r['traceProfile'] for r in rows)), 'physicalBytes': source.stat().st_size},
    'sourceMode': fg['activeMode'],
    'requestedSourceSize': [1920, 1080],
    'observedDecodedSourceSizes': sorted({(r['payload']['frameInterpolation']['currentSource']['sourceWidth'], r['payload']['frameInterpolation']['currentSource']['sourceHeight']) for r in supply if r['payload'].get('frameInterpolation', {}).get('currentSource', {}).get('sourceWidth', 0) > 0}),
    'sourceChanges': [{'seq': r['seq'], 'sourceWidth': r['payload']['sourceWidth'], 'sourceHeight': r['payload']['sourceHeight'], 'workHeight': r['payload']['workHeight'], 'surfaceRevision': r['payload']['surfaceRevision']} for r in by_event['frameInterpolationSourceChanged']],
    'finalDisplaySeq': displays[-1]['seq'],
    'finalOriginalCounts': {k: final_display[k] for k in ['submitCount', 'presentCount', 'drawablePresentCount', 'displayedCount', 'generatedDrawablePresentCount']},
    'frameGeneration': {k: fg[k] for k in ['attemptedCount', 'readyCount', 'submittedCount', 'presentedCount', 'onTimePresentCount', 'missingPresentationTimeCount', 'gpuFailureCount', 'skippedByReason', 'discardedBeforeSubmitByReason']},
    'generatedTimings': fg['timings'],
    'finalPipeline': v,
    'tailLatencyMs': {k: final_display[k] for k in ['submitToPresentP95Ms', 'submitToPresentP99Ms', 'submitToDrawablePresentP95Ms', 'submitToDrawablePresentP99Ms']},
    'steadyWindow': {'selection': 'complete aligned windows after last fps<25 or freezeCount increase', 'boundaryMonotonicMs': last_bad_end, 'firstDisplaySeq': steady_display[0]['seq'], 'lastDisplaySeq': steady_display[-1]['seq'], 'windows': len(steady_display), 'seconds': seconds, 'decodedFrames': decoded, 'decodedFPS': decoded / seconds, 'originalCounts': counts, 'originalFPS': {k: value / seconds for k, value in counts.items()}, 'drawableToGpuRatio': counts['drawablePresentCountDelta'] / counts['presentCountDelta'], 'lostPositiveDelta': positive_lost, 'lostNegativeDelta': negative_lost, 'lostNetDelta': positive_lost + negative_lost, 'nackDelta': final_rtc['nackCount'] - base_rtc['nackCount'], 'pliDelta': final_rtc['pliCount'] - base_rtc['pliCount'], 'generatedPresented': fg['presentedCount'], 'generatedPresentedFPS': fg['presentedCount'] / seconds, 'combinedObservedFPS': (counts['drawablePresentCountDelta'] + fg['presentedCount']) / seconds},
    'clockAndBaseline': {'firstFrozenBaselineSeq': first_baseline['seq'], 'baselineFrozenMs': v['baselineFrozenAgeMs'], 'postFreezeSampleCounts': dict(collections.Counter(r['payload']['videoPipeline']['baselineSampleCount'] for r in post_baseline)), 'postFreezeEpochs': [list(k) for k in sorted({(r['payload']['videoPipeline']['budgetEpoch'], r['payload']['videoPipeline']['displayEpoch'], r['payload']['videoPipeline']['formatEpoch']) for r in post_baseline})], 'zeroRefreshAnchors': [{'seq': r['seq'], 'clockSampleAgeMs': r['payload']['videoPipeline']['clockSampleAgeMs'], 'baselineSampleCount': r['payload']['videoPipeline']['baselineSampleCount'], 'budgetEpoch': r['payload']['videoPipeline']['budgetEpoch']} for r in post_baseline_zero]},
    'quality': {'statesWithSupply': dict(collections.Counter(r['payload']['videoPipeline']['state'] for r in supply)), 'levelsWithSupply': dict(collections.Counter(r['payload']['videoPipeline']['qualityLevel'] for r in supply)), 'transitions': quality_transitions},
    'budgetArithmeticAtFinalSnapshot': {'admissionCapMs': admission_cap, 'necessaryMs': necessary, 'marginMs': admission_cap - necessary, 'candidateCachedP95Ms': v['candidateMs'], 'cachedCandidateSubstitution': {'assumedInitialMs': 2, 'hypotheticalMarginMs': admission_cap - necessary - (v['candidateMs'] - 2)}, 'governorReasonNotInstrumented': True, 'thermalLevelNotInstrumented': True},
    'network': {k: final_rtc[k] for k in ['rttMs', 'jitterMs', 'packetsReceived', 'packetsLost', 'nackCount', 'pliCount', 'freezeCount', 'freezeDurationMs', 'receiveBitrateBps', 'jitterBufferMs', 'jitterBufferTargetMs', 'audioJitterBufferMs', 'audioJitterBufferTargetMs']},
    'networkPeaks': {'rttMs': max(r['payload'].get('rttMs') or 0 for r in rtc), 'audioJitterBufferMs': max(r['payload'].get('audioJitterBufferMs') or 0 for r in rtc)},
    'decoderFeedback': {k: by_event['frameFeedback'][-1]['payload'][k] for k in ['decoderImplementation', 'decoderCreateCount', 'decoderReleaseCount', 'pendingFrameCount', 'discardedDecodeCount', 'sentFrameCount']},
    'input': {k: input_snapshot[k] for k in ['acceptedEdges', 'pendingEdges', 'eventToSendSampleCount', 'eventToSendP95Ms', 'eventToSendP99Ms']},
    'displayRecoveryActions': len(by_event['displayRecoverySelected']),
    'limitations': ['network and decoded resolution differ from previous run', 'original lifetime count has nine invalid presentation timestamps and one pending drawable reservation', 'no per-frame admission/governor rejection reasons or thermal samples', 'no receive ReferenceChain/cleanAnchor or retransmission pairing facts', 'no input edge or physical A/V/power evidence', 'file begins at seq73 and ends during streaming'],
}
print(json.dumps(analysis, ensure_ascii=False, indent=2))
