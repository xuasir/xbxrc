import collections, hashlib, json, sys
from pathlib import Path

source = Path(sys.argv[1])
rows = [json.loads(line) for line in source.read_text().splitlines()]
by_event = collections.defaultdict(list)
for row in rows:
    by_event[row['event']].append(row)
displays = by_event['displayHealthSnapshot']
rtc = by_event['rtcHealthSnapshot']
p = displays[-1]['payload']
last_rtc = rtc[-1]['payload']
steady_displays = [r for r in displays if r['payload'].get('sampledAtMonotonicMs', 0) >= 105282000 and r['payload'].get('sampleWindowMs', 0) > 0 and r['payload'].get('counterReset') is False]
steady_rtc = [r for r in rtc if r['payload'].get('sampledAtMonotonicMs', 0) >= 105282000 and r['payload'].get('sampleWindowMs', 0) > 0 and r['payload'].get('counterReset') is False]
seconds = sum(r['payload']['sampleWindowMs'] for r in steady_displays) / 1000
rtc_seconds = sum(r['payload']['sampleWindowMs'] for r in steady_rtc) / 1000
counts = {k: sum(r['payload'].get(k, 0) or 0 for r in steady_displays) for k in ['submitCountDelta', 'presentCountDelta', 'drawablePresentCountDelta']}
decoded = sum(r['payload'].get('framesDecodedDelta', 0) or 0 for r in steady_rtc)
active_supply = [r for r in displays if r['payload'].get('videoPipeline', {}).get('transportFPS', 0) > 0]
interpolation = p['frameInterpolation']
analysis = {
    'source': str(source), 'sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
    'rows': len(rows), 'sessionCount': len(set(r['sessionId'] for r in rows)),
    'sequenceRange': [rows[0]['seq'], rows[-1]['seq']],
    'timeRangeTsMs': [rows[0]['tsMs'], rows[-1]['tsMs']],
    'settingsConfirmedByUser': {'frameGeneration': True, 'superResolution': False},
    'sourceMode': interpolation['activeMode'],
    'requestedSourceSize': [1920, 1080],
    'observedDecodedSourceSizes': sorted({(r['payload']['frameInterpolation']['currentSource']['sourceWidth'], r['payload']['frameInterpolation']['currentSource']['sourceHeight']) for r in active_supply if r['payload'].get('frameInterpolation', {}).get('currentSource', {}).get('sourceWidth', 0) > 0}),
    'finalDisplaySeq': displays[-1]['seq'],
    'finalOriginalCounts': {k: p[k] for k in ['submitCount', 'presentCount', 'drawablePresentCount', 'displayedCount']},
    'frameGeneration': {k: interpolation[k] for k in ['attemptedCount', 'readyCount', 'submittedCount', 'presentedCount', 'missingPresentationTimeCount', 'gpuFailureCount', 'skippedByReason', 'discardedBeforeSubmitByReason']},
    'finalPipeline': p['videoPipeline'],
    'tailLatencyMs': {k: p[k] for k in ['submitToPresentP95Ms', 'submitToPresentP99Ms', 'submitToDrawablePresentP95Ms', 'submitToDrawablePresentP99Ms']},
    'generatedGpuP95Ms': interpolation['timings']['totalGPU']['p95Ms'],
    'steadyWindow': {
        'startThresholdMonotonicMs': 105282000, 'displayWindows': len(steady_displays),
        'rtcWindows': len(steady_rtc), 'displaySeconds': seconds, 'rtcSeconds': rtc_seconds,
        'originalCounts': counts, 'decodedFrames': decoded,
        'decodedFPS': decoded / rtc_seconds,
        'originalGpuCompletionFPS': counts['presentCountDelta'] / seconds,
        'recordedOriginalDrawableFPS': counts['drawablePresentCountDelta'] / seconds,
        'recordedOriginalDrawableToGpuRatio': counts['drawablePresentCountDelta'] / counts['presentCountDelta'],
        'newPacketsLost': sum(r['payload'].get('packetsLostDelta', 0) or 0 for r in steady_rtc),
        'actualScreenFPSConclusion': 'requires corrected callback accounting and new device trace',
    },
    'statesWithSourceSupply': dict(collections.Counter(r['payload']['videoPipeline']['state'] for r in active_supply)),
    'refreshWithSourceSupply': dict(collections.Counter(r['payload']['videoPipeline']['actualRefreshHz'] for r in active_supply)),
    'network': {
        'maximumRTTMs': max(r['payload'].get('rttMs', 0) or 0 for r in rtc),
        'finalRTTMs': last_rtc['rttMs'],
        'packetsReceived': last_rtc['packetsReceived'], 'packetsLost': last_rtc['packetsLost'],
        'cumulativeLossFraction': last_rtc['packetsLost'] / (last_rtc['packetsReceived'] + last_rtc['packetsLost']),
        'nackCount': last_rtc['nackCount'], 'pliCount': last_rtc['pliCount'],
        'freezeCount': last_rtc['freezeCount'], 'freezeDurationMs': last_rtc['freezeDurationMs'],
        'tailVideoJitterBufferMs': last_rtc['jitterBufferMs'],
        'tailVideoJitterBufferTargetMs': last_rtc['jitterBufferTargetMs'],
        'maximumAudioJitterBufferMs': max(r['payload'].get('audioJitterBufferMs', 0) or 0 for r in rtc),
        'tailAudioJitterBufferMs': last_rtc['audioJitterBufferMs'],
        'tailAudioJitterBufferTargetMs': last_rtc['audioJitterBufferTargetMs'],
    },
    'displayRecovery': [
        {'seq': r['seq'], 'event': r['event'], 'payload': {k: v for k, v in r['payload'].items() if k in ['displayRecoveryEligible', 'videoPresentAgeMs', 'inboundFps', 'decodeFps', 'presentFps', 'networkPressure', 'reason', 'renderEpoch', 'outcome']}}
        for r in rows if r['seq'] in [354, 355, 356, 357]
    ],
    'decoderFeedback': {k: by_event['frameFeedback'][-1]['payload'][k] for k in ['decoderImplementation', 'decoderCreateCount', 'decoderReleaseCount', 'pendingFrameCount', 'discardedDecodeCount', 'sentFrameCount']},
    'limitations': ['trace starts at sequence 29 and ends during streaming', 'no receive ReferenceChain/cleanAnchor facts', 'no accepted input edge or event-to-send samples', 'no device power or actual A/V measurement', 'budget invalidation mechanism reproduced; individual missing callbacks lack reject-reason rows'],
}
print(json.dumps(analysis, ensure_ascii=False, indent=2))
