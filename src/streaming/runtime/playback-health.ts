import type { PlayerEvents } from '../../player/api/events'
import type { BrowserPlaybackStats } from '../../player/domain/media'
import type { BrowserReceiveArrivalObservation } from '../../player/domain/stats'

export type PlaybackObservation = PlayerEvents['stats.browserObservation']

export function compactAudio(stats: BrowserPlaybackStats | undefined, detail = true): Record<string, unknown> | undefined {
  const output = stats?.audioPlayback
  const source = stats?.audioStats
  if (!output && !source?.supported)
    return undefined
  return {
    state: output?.state,
    audioGeneration: output?.generation,
    intentionallySilent: output?.intentionallySilent,
    ...(detail
      ? {
          route: output?.route,
          trackState: output?.trackState,
          trackMuted: output?.trackMuted,
          contextState: output?.contextState,
          requestedChannelCount: output?.format?.requestedChannelCount,
          effectiveChannelCount: output?.format?.effectiveChannelCount,
          codecChannelCount: output?.format?.codecChannelCount,
          sourceChannelCount: output?.format?.sourceChannelCount,
          channelSource: output?.format?.source,
          outputChannelCount: output?.outputChannelCount,
          channelFallbackReason: output?.channelFallbackReason,
          recoveryAttempts: output?.recoveryAttempts,
          recoveryReason: output?.recoveryReason,
          errorKind: output?.errorKind,
        }
      : {}),
    audioStats: source?.supported
      ? {
          jitterBufferMs: measured(source.jitterBufferMs),
          jitterBufferTargetMs: measured(source.jitterBufferTargetMs),
          jitterBufferMinimumMs: measured(source.jitterBufferMinimumMs),
          packetsReceivedTotal: source.packetsReceivedTotal,
          samplesReceivedTotal: source.samplesReceivedTotal,
          concealedSamplesTotal: source.concealedSamplesTotal,
          insertedSamplesTotal: source.insertedSamplesTotal,
          removedSamplesTotal: source.removedSamplesTotal,
          ...(detail
            ? {
                coverageMs: source.coverageMs,
                progressObserved: source.progressObserved,
                samplesPerSecond: measured(source.samplesPerSecond),
                concealedRatio: measured(source.concealedRatio, 4),
                insertedSamplesDelta: source.insertedSamplesDelta,
                removedSamplesDelta: source.removedSamplesDelta,
                playoutDeltaMs: measured(source.playoutDeltaMs),
                playoutEstimateState: source.playoutEstimateState,
              }
            : {}),
          resetReason: source.resetReason,
          recoveryWindow: source.recoveryWindow
            ? { ...(detail ? { sampleCount: source.recoveryWindow.sampleCount, maxSampleGapMs: source.recoveryWindow.maxSampleGapMs } : {}), coverageMs: source.recoveryWindow.coverageMs, concealedRatio: measured(source.recoveryWindow.concealedRatio, 4), maxConcealedRatio: measured(source.recoveryWindow.maxConcealedRatio, 4) }
            : undefined,
        }
      : undefined,
  }
}

/** 生产状态行保留决策与回执，完整累计事实由连续健康桶承载。 */
export function compactAudioBufferObservation(stats: BrowserPlaybackStats | undefined, scope: 'action' | 'decision', detailed = false): Record<string, unknown> | undefined {
  if (detailed)
    return compactAudio(stats)
  const output = stats?.audioPlayback
  const window = stats?.audioStats?.supported ? stats.audioStats.recoveryWindow : undefined
  return {
    state: output?.state,
    audioGeneration: output?.generation,
    audioStats: scope === 'decision' && window
      ? { recoveryWindow: { coverageMs: window.coverageMs, sampleCount: window.sampleCount, maxSampleGapMs: window.maxSampleGapMs, concealedRatio: measured(window.concealedRatio, 4), maxConcealedRatio: measured(window.maxConcealedRatio, 4) } }
      : undefined,
  }
}
export const COUNTERS = ['received', 'decoded', 'videoPresent', 'callbacks', 'rendererSubmit', 'framesDropped', 'freezeCount', 'callbackGaps', 'presentedJumps', 'overwrites', 'rateLimitDrops', 'burstDrops', 'duplicates', 'submitFailures', 'packetsReceived', 'bytesReceived', 'keyframes', 'pli', 'fir', 'nack', 'read', 'delivered', 'readerOverwrites', 'staleDrops', 'pressureDrops', 'candidateStaleDrops', 'identityDrops'] as const
export type Counter = typeof COUNTERS[number]
export type Counters = Partial<Record<Counter, number>>

export function compactAudioBufferRecovery(recovery: PlaybackTraceFacts['audioBufferRecovery'] | null): Record<string, unknown> {
  return {
    bufferRecoveryPhase: recovery?.phase,
    bufferRecoveryEffect: recovery?.effect,
    bufferRecoveryReason: recovery?.reason,
    bufferAttemptCount: recovery?.attemptCount,
    bufferRetryArmed: recovery?.retryArmed,
    bufferCooldownRemainingMs: recovery?.cooldownRemainingMs,
  }
}

export interface PlaybackTraceFacts {
  audioBufferRecovery?: { phase: string, generation: number, effect?: string | null, reason?: string, attemptCount?: number, retryArmed?: boolean, cooldownRemainingMs?: number }
  lifecyclePhase: string
  expectedFps: number
  networkState: string
  recoveryCause: string
  firstFrameStage: string
  presentationMilestone: string
  controlChannelState: string
  controlChannelSendFailBurst?: number
  actionPending: boolean
  configuration: Record<string, unknown>
  capabilities: Record<string, unknown>
  visibility?: string
}

export function measured(value: unknown, decimals = 2): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? Number(value.toFixed(decimals)) : undefined
}

export function observationIdentity(observation: PlaybackObservation): string {
  const { sample, stats } = observation
  return [sample.peerGeneration, sample.inboundVideo?.id, stats.statsVideoGeneration, stats.rendererGeneration, stats.rendererKind, stats.rendererTargetFps, stats.renderSourceWidth, stats.renderSourceHeight].join(':')
}

export function counterIdentity(counter: Counter, observation: PlaybackObservation): string {
  if (observation.stats.hybridVideo && ['received', 'decoded', 'videoPresent', 'callbacks', 'rendererSubmit', 'overwrites'].includes(counter))
    return `metal:${observation.stats.hybridVideo.epoch}`
  if (['pressureDrops', 'candidateStaleDrops', 'identityDrops'].includes(counter))
    return `${observation.sample.peerGeneration}:${observation.stats.rendererGeneration}:${observation.stats.rendererAdmission?.generation}`
  if (['read', 'delivered', 'readerOverwrites', 'staleDrops'].includes(counter))
    return `${observation.sample.peerGeneration}:${observation.stats.rendererGeneration}:${observation.stats.rendererExecution?.scope?.readerGeneration ?? observation.stats.rendererDecodedFrameSupply?.readerGeneration}:${observation.stats.rendererExecution?.scope?.linkEpoch}`
  if (['rendererSubmit', 'overwrites', 'rateLimitDrops', 'burstDrops', 'duplicates', 'submitFailures'].includes(counter))
    return `${observation.sample.peerGeneration}:${observation.stats.rendererKind}:${observation.stats.rendererGeneration}`
  if (['videoPresent', 'callbacks', 'callbackGaps', 'presentedJumps'].includes(counter))
    return `${observation.sample.peerGeneration}:${observation.stats.statsVideoGeneration}`
  return `${observation.sample.peerGeneration}:${observation.sample.inboundVideo?.id}`
}

export function readCounters({ sample, stats }: PlaybackObservation): Counters {
  const video = sample.inboundVideo
  return {
    received: measured(stats.hybridVideo?.received ?? video?.framesReceived, 0),
    decoded: measured(stats.hybridVideo ? stats.hybridVideo.decoded : video?.framesDecoded, 0),
    read: measured(stats.rendererExecution?.link?.readFrames ?? (stats.rendererDecodedFrameSupply?.workerReadFrames || stats.rendererDecodedFrameSupply?.receivedMessages), 0),
    delivered: measured(stats.rendererExecution?.link?.deliveredFrames ?? stats.rendererDecodedFrameSupply?.deliveredFrames, 0),
    readerOverwrites: measured(stats.rendererExecution?.link?.overwrittenFrames ?? stats.rendererDecodedFrameSupply?.workerOverwriteCount, 0),
    staleDrops: measured(stats.rendererExecution?.link?.staleDrops ?? stats.rendererDecodedFrameSupply?.staleFrameDropCount, 0),
    videoPresent: measured(stats.videoPresentFramesTotal, 0),
    callbacks: measured(stats.videoCallbacksTotal, 0),
    rendererSubmit: measured(stats.rendererKind === 'video' ? stats.videoPresentFramesTotal : stats.rendererSubmittedFramesTotal, 0),
    framesDropped: measured(video?.framesDropped, 0),
    freezeCount: measured(video?.freezeCount, 0),
    callbackGaps: measured(stats.callbackGapCountTotal, 0),
    presentedJumps: measured(stats.presentedFramesJumpCountTotal, 0),
    overwrites: measured(stats.rendererLatestOverwriteCount, 0),
    rateLimitDrops: measured(stats.rendererRateLimitDropCount, 0),
    burstDrops: measured(stats.rendererBurstDropCount, 0),
    pressureDrops: stats.rendererAdmission?.policy === 'gpu-pressure' ? stats.rendererAdmission.pressureDrops : undefined,
    candidateStaleDrops: stats.rendererAdmission?.policy === 'gpu-pressure' ? stats.rendererAdmission.staleDrops : undefined,
    identityDrops: stats.rendererAdmission?.policy === 'gpu-pressure' ? stats.rendererAdmission.identityDrops : undefined,
    duplicates: measured(stats.rendererDuplicateDrawCount, 0),
    submitFailures: measured(stats.rendererSubmitFailureCount, 0),
    packetsReceived: measured(video?.packetsReceived, 0),
    bytesReceived: measured(video?.bytesReceived, 0),
    keyframes: measured(video?.keyFramesDecoded, 0),
    pli: measured(video?.pliCount, 0),
    fir: measured(video?.firCount, 0),
    nack: measured(video?.nackCount, 0),
  }
}

function timing(value: unknown): Record<string, number> | undefined {
  if (!value || typeof value !== 'object')
    return undefined
  const source = value as Record<string, unknown>
  return Object.fromEntries(['retained', 'p95Ms', 'p99Ms', 'maxMs'].flatMap((key) => {
    const value = measured(source[key])
    return value === undefined ? [] : [[key === 'retained' ? 'count' : key, value]]
  }))
}

export function compactTimings(observation: PlaybackObservation): Record<string, unknown> {
  const { stats } = observation
  const completion = stats.rendererGpuTiming?.completion
  return {
    timing: { duration: timing(stats.rendererTiming?.duration), upload: timing(stats.rendererTiming?.upload), submit: timing(stats.rendererTiming?.submit), interval: timing(stats.rendererTiming?.interval) },
    gpuTiming: { state: stats.rendererGpuTiming?.state, stage: stats.rendererGpuTiming?.stage, scope: stats.rendererGpuTiming?.scope, queryCount: stats.rendererGpuTiming?.queryCount, disjointCount: stats.rendererGpuTiming?.disjointCount, duration: timing(stats.rendererGpuTiming?.duration), completion: completion ? { state: completion.state, completed: completion.completed, timeouts: completion.timeouts, insertionCpuMaxMs: measured(completion.insertionCpuMaxMs), failureReason: completion.failureReason, latest: completion.latest ? { submittedAtMs: measured(completion.latest.submittedAtMs, 1), insertedAtMs: measured(completion.latest.insertedAtMs, 1), observedAtMs: measured(completion.latest.observedAtMs, 1), lowerBoundMs: measured(completion.latest.lowerBoundMs), upperBoundMs: measured(completion.latest.upperBoundMs) } : undefined } : undefined },
    plan: stats.rendererPlan ? { key: stats.rendererPlan.programKey, passes: stats.rendererPlan.passes, target: stats.rendererPlan.intermediateTarget.precision, bytes: stats.rendererPlan.intermediateTarget.allocatedBytes, importY: stats.rendererPlan.videoImportY } : undefined,
    // [模式、原因、代次、源周期、提交、压力释放、过期释放、身份释放]。
    admission: stats.rendererAdmission?.policy === 'gpu-pressure' ? [stats.rendererAdmission.mode, stats.rendererAdmission.reason, stats.rendererAdmission.generation, measured(stats.rendererAdmission.sourcePeriodMs), stats.rendererAdmission.admitted, stats.rendererAdmission.pressureDrops, stats.rendererAdmission.staleDrops, stats.rendererAdmission.identityDrops] : undefined,
    timingScope: 'retainedSamples',
  }
}

export function compactDecodedSupply(stats: BrowserPlaybackStats): Record<string, unknown> {
  const supply = stats.rendererDecodedFrameSupply
  return {
    rendererKind: stats.rendererKind,
    rendererGeneration: stats.rendererGeneration,
    rendererFrameSource: stats.rendererFrameSource,
    execution: stats.rendererExecution ? { mode: stats.rendererExecution.mode, scope: stats.rendererExecution.scope, renderEpoch: stats.rendererExecution.renderEpoch, snapshotAgeMs: measured(stats.rendererExecution.snapshotAgeMs), skewMs: measured(stats.rendererObservationSkewMs) } : undefined,
    sampleId: stats.statsSampleId,
    sampledAtMs: stats.statsSampledAtMs,
    sampleAgeMs: stats.statsSampledAtMs === undefined ? undefined : measured(performance.now() - stats.statsSampledAtMs),
    timing: { receiveToSubmit: timing(stats.rendererTiming?.receiveToSubmit), readToSubmit: timing(stats.rendererTiming?.readToSubmit) },
    decodedSupply: supply
      ? {
          readerGeneration: supply.readerGeneration,
          read: supply.workerReadFrames,
          sent: supply.workerSentFrames,
          overwrites: supply.workerOverwriteCount,
          acks: supply.workerAckCount,
          received: supply.receivedMessages,
          delivered: supply.deliveredFrames,
          staleDrops: supply.staleFrameDropCount,
          invalidClocks: supply.invalidClockCount,
          unknownClocks: supply.unknownClockCount,
          adjustedClocks: supply.adjustedClockCount,
          supplyClock: supply.clock ? { state: supply.clock.state, uncertaintyMs: measured(supply.clock.uncertaintyMs), offsetMs: measured(supply.clock.offsetMs) } : undefined,
          ackDeliveryStatus: supply.ackDeliveryStatus,
          pixelFormat: supply.framePixelFormat,
          frameTimestampUs: measured(supply.frameTimestampUs, 0),
          timestampOrder: supply.timestampOrder,
          frameDurationUs: measured(supply.frameDurationUs, 0),
          budgetQualification: supply.budgetQualification,
          mediaAge: supply.mediaAge ? { state: supply.mediaAge.state, lowerBoundMs: measured(supply.mediaAge.lowerBoundMs), catchup: supply.mediaAge.catchup, observedAtMs: measured(supply.mediaAge.observedAtMs, 1) } : undefined,
          mediaAgeDrops: supply.mediaAgeDropCount,
          lastSequence: supply.lastReadSequence,
          receiveAgeMs: measured(supply.receiveAgeMs),
          workerObservationAgeMs: measured(supply.workerObservationAgeMs),
          deliveryBudgetMs: supply.deliveryBudgetMs,
          ...Object.fromEntries(Object.entries(supply.timing).flatMap(([key, value]) => [[`${key}P95Ms`, measured(value.p95Ms)], [`${key}MaxMs`, measured(value.maxMs)]])),
        }
      : undefined,
    timingScope: 'retainedSamples',
  }
}

function compactWindows({ stats }: PlaybackObservation) {
  const compact = (window: NonNullable<typeof stats.browserStatsWindows>['short'] | undefined) => {
    if (!window)
      return undefined
    const counterMs = { received: measured(window.receivedCoverageMs), decoded: measured(window.decodeCoverageMs), videoPresent: measured(window.videoCoverageMs), callbacks: measured(window.callbackCoverageMs), rendererSubmit: measured(window.rendererCoverageMs) }
    const coverageValues = Object.values(counterMs)
    const coverage = coverageValues.every(value => value !== undefined && value === coverageValues[0]) ? { coverageMs: coverageValues[0] } : { counterMs }
    return { ...Object.fromEntries(['sampleCount', 'durationMs', 'inboundFpsAvg', 'decodeFpsAvg', 'videoPresentFpsAvg', 'callbackFpsAvg', 'rendererSubmitFpsAvg']
      .flatMap((key) => {
        const value = measured(window[key as keyof typeof window])
        return value === undefined ? [] : [[key, value]]
      })), ...coverage }
  }
  return { short: compact(stats.browserStatsWindows?.short), long: compact(stats.browserStatsWindows?.long) }
}

function healthTrace(trace: Record<string, unknown>): Record<string, unknown> {
  const keys = ['profile', 'inFlight', 'pending', 'pendingBytes', 'dropped', 'droppedEssential', 'coalesced', 'ipcFailed', 'ipcTimedOut', 'producerRowOversized', 'queueFull', 'rowOversized', 'writerUnavailable', 'ackMissing', 'backendSampleAgeMs']
  const backend = trace.backend as Record<string, unknown> | undefined
  return { ...Object.fromEntries(keys.filter(key => trace[key] !== undefined).map(key => [key, trace[key]])), backend: backend ? Object.fromEntries(['flushedSequence', 'ioFailures', 'essentialDropped', 'keyDropped', 'oversizedDropped', 'ioDropped'].filter(key => backend[key] !== undefined).map(key => [key, backend[key]])) : undefined }
}

export function compactReceiveArrival(arrival: BrowserReceiveArrivalObservation | undefined): Record<string, unknown> | undefined {
  return arrival ? Object.fromEntries(Object.entries(arrival).flatMap(([key, value]) => value === undefined ? [] : [[key, typeof value === 'number' ? measured(value) : value]])) : undefined
}

const ARRIVAL_COUNTERS = ['videoPacketsDelta', 'audioPacketsDelta', 'inboundPacketsDelta', 'inboundBytesDelta', 'outboundBytesDelta'] as const
const ARRIVAL_MAXIMA = ['videoPacketAgeMs', 'audioPacketAgeMs', 'pairPacketAgeMs', 'videoIdleMs', 'audioIdleMs', 'inboundIdleMs'] as const
const ARRIVAL_STATES = ['unknown', 'receiving', 'video-idle', 'media-idle', 'transport-idle'] as const

/** 接收空洞的250ms事实按同窗覆盖累计；末样本恢复后保留窗口最强空洞。 */
class ArrivalWindow {
  private observed = false
  private state: BrowserReceiveArrivalObservation['state'] = 'unknown'
  private source?: BrowserReceiveArrivalObservation['transportSource']
  private counters: Partial<Record<typeof ARRIVAL_COUNTERS[number], number>> = {}
  private coverage: Partial<Record<typeof ARRIVAL_COUNTERS[number], number>> = {}
  private maxima: Partial<Record<typeof ARRIVAL_MAXIMA[number], number>> = {}
  private resets = new Set<string>()

  observe(arrival: BrowserReceiveArrivalObservation, intervalQualified: boolean): void {
    this.observed = true
    this.source = arrival.transportSource
    if (arrival.resetReason)
      this.resets.add(arrival.resetReason)
    for (const key of ARRIVAL_MAXIMA) {
      const value = arrival[key]
      if (value !== undefined && Number.isFinite(value) && value >= 0)
        this.maxima[key] = Math.max(this.maxima[key] ?? 0, value)
    }
    if (!intervalQualified || arrival.resetReason || !arrival.elapsedMs)
      return
    if (ARRIVAL_STATES.indexOf(arrival.state) > ARRIVAL_STATES.indexOf(this.state))
      this.state = arrival.state
    for (const key of ARRIVAL_COUNTERS) {
      const value = arrival[key]
      if (value !== undefined && Number.isFinite(value) && value >= 0) {
        this.counters[key] = (this.counters[key] ?? 0) + value
        this.coverage[key] = (this.coverage[key] ?? 0) + arrival.elapsedMs
      }
    }
  }

  payload(): Record<string, unknown> | undefined {
    if (!this.observed)
      return undefined
    const coverageValues = ARRIVAL_COUNTERS.map(key => this.coverage[key] ?? 0)
    const common = coverageValues.every(value => value === coverageValues[0])
    return {
      state: this.state,
      transportSource: this.source,
      ...(common ? { coverageMs: coverageValues[0] } : { counterMs: Object.fromEntries(ARRIVAL_COUNTERS.map((key, index) => [key.slice(0, -5), measured(coverageValues[index])])) }),
      ...this.counters,
      ...Object.fromEntries(Object.entries(this.maxima).map(([key, value]) => [`max${key[0]!.toUpperCase()}${key.slice(1)}`, measured(value)])),
      resetReasons: this.resets.size ? [...this.resets] : undefined,
    }
  }
}

/** 每个已提交区间只累计一次；公布时使用实际采集边界。 */
export class PlaybackHealthWindow {
  latest?: PlaybackObservation
  startMs?: number
  sampleCount = 0
  validSampleCount = 0
  validMs = 0
  maxSampleGapMs = 0
  maxCallbackIntervalMs = 0
  maxPresentedFramesDelta = 0
  maxSubmitAgeMs = 0
  maxVideoPresentAgeMs = 0
  delta: Counters = {}
  private packetsLostDelta = 0
  private decodeTimeMs = 0
  private processingDelayMs = 0
  private firstSampleId?: string
  private previousCounters: Counters = {}
  private counterMs: Counters = {}
  private resets = new Set<string>()
  private arrival = new ArrivalWindow()

  observe(observation: PlaybackObservation): void {
    if (observation.sample.sampleId !== undefined && observation.sample.sampleId === this.latest?.sample.sampleId)
      return
    if (this.latest && observation.sample.sampledAtMs <= this.latest.sample.sampledAtMs)
      return
    const previous = this.latest
    const elapsed = previous ? observation.sample.sampledAtMs - previous.sample.sampledAtMs : 0
    const counters = readCounters(observation)
    this.startMs ??= observation.sample.sampledAtMs
    this.firstSampleId ??= observation.sample.sampleId
    this.sampleCount++
    this.maxSampleGapMs = Math.max(this.maxSampleGapMs, elapsed)
    const valid = observation.stats.statsObservationState === 'fresh' && observation.sample.inboundVideo !== undefined
      && observation.sample.sampleId !== undefined && observation.sample.sampleId === observation.stats.statsSampleId
      && elapsed > 0 && elapsed <= 1500 && !observation.sample.deltaResetReason
      && previous!.sample.sampledAtMs >= this.startMs
    if (observation.sample.deltaResetReason)
      this.resets.add('counterReset')
    if (previous && observationIdentity(previous) !== observationIdentity(observation))
      this.resets.add('generationReset')
    if (observation.sample.receiveArrival && observation.stats.statsObservationState === 'fresh'
      && observation.sample.sampleId !== undefined && observation.sample.sampleId === observation.stats.statsSampleId) {
      this.arrival.observe(observation.sample.receiveArrival, previous !== undefined && previous.sample.sampledAtMs >= this.startMs && elapsed === observation.sample.receiveArrival.elapsedMs)
    }
    if (valid) {
      this.validSampleCount++
      this.validMs += elapsed
      for (const key of COUNTERS) {
        const current = counters[key]
        const before = this.previousCounters[key]
        if (current !== undefined && before !== undefined && current >= before && counterIdentity(key, observation) === counterIdentity(key, previous!)) {
          this.delta[key] = (this.delta[key] ?? 0) + current - before
          this.counterMs[key] = (this.counterMs[key] ?? 0) + elapsed
        }
        else if (current !== undefined && before !== undefined && current < before) {
          this.resets.add('counterReset')
        }
      }
      this.packetsLostDelta += observation.sample.delta?.packetsLostDelta ?? 0
      this.decodeTimeMs += (observation.sample.delta?.totalDecodeTimeDelta ?? 0) * 1000
      this.processingDelayMs += (observation.sample.delta?.totalProcessingDelayDelta ?? 0) * 1000
    }
    this.maxCallbackIntervalMs = Math.max(this.maxCallbackIntervalMs, observation.stats.maxCallbackIntervalMs ?? 0)
    this.maxPresentedFramesDelta = Math.max(this.maxPresentedFramesDelta, observation.stats.maxPresentedFramesDelta ?? 0)
    this.maxSubmitAgeMs = Math.max(this.maxSubmitAgeMs, observation.stats.rendererSubmitAgeMs ?? 0)
    this.maxVideoPresentAgeMs = Math.max(this.maxVideoPresentAgeMs, observation.stats.videoPresentAgeMs ?? 0)
    this.previousCounters = counters
    this.latest = observation
  }

  payload(now: number, facts: PlaybackTraceFacts, healthSequence: number, trace: Record<string, unknown>, partial = false, collection?: { pending: boolean, startedAtMs: number }): Record<string, unknown> {
    const observation = this.latest
    const sample = observation?.sample
    const stats = observation?.stats
    const video = sample?.inboundVideo
    const stale = sample === undefined || now - sample.sampledAtMs > 1000
    partial ||= this.resets.size > 0
    const endMs = stale || (partial && this.sampleCount === 0) ? now : sample.sampledAtMs
    const startMs = this.startMs ?? now - 1000
    const elapsedMs = Math.max(0, endMs - startMs)
    const rate = (counter: Counter) => this.validMs > 0 && elapsedMs > 0 && this.delta[counter] !== undefined
      ? measured(this.delta[counter]! * 1000 / elapsedMs)
      : undefined
    const allTotals = observation ? readCounters(observation) : {}
    // rVFC与Reader累计另由会话summary/decodedSupply记录，健康桶保留完整同窗delta。
    const totals = Object.fromEntries(['received', 'decoded', 'rendererSubmit', 'framesDropped', 'freezeCount', 'keyframes', 'pli', 'fir', 'nack'].filter(key => allTotals[key as Counter] !== undefined).map(key => [key, allTotals[key as Counter]]))
    return {
      productionContractVersion: 1,
      healthSequence,
      sampleId: sample?.sampleId,
      sampledAtMs: measured(sample?.sampledAtMs, 1),
      sampleAgeMs: sample ? measured(now - sample.sampledAtMs, 1) : undefined,
      collectionDurationMs: measured(sample?.collectionDurationMs),
      visibility: facts.visibility,
      collection: { state: collection?.pending ? 'pending' : stale ? 'stale' : stats?.statsObservationState ?? 'unavailable', ageMs: collection?.pending ? measured(now - collection.startedAtMs, 1) : undefined },
      observationState: stale ? 'stale' : stats?.statsObservationState ?? 'unavailable',
      counterObservationState: sample?.sampleId !== undefined && sample.sampleId === stats?.statsSampleId ? 'matched' : 'unavailable',
      peerGeneration: sample?.peerGeneration,
      videoGeneration: stats?.statsVideoGeneration,
      rendererGeneration: stats?.rendererGeneration,
      rendererKind: stats?.rendererKind,
      rendererTargetFps: stats?.rendererTargetFps,
      connectionState: sample?.connectionState,
      lifecyclePhase: facts.lifecyclePhase,
      expectedFps: measured(facts.expectedFps),
      window: { startMs: measured(startMs, 1), endMs: measured(endMs, 1), elapsedMs: measured(elapsedMs, 1), sampleCount: this.sampleCount, validSampleCount: this.validSampleCount, firstSampleId: this.firstSampleId, lastSampleId: sample?.sampleId, partial, resetReasons: [...this.resets] },
      coverage: { elapsedMs: measured(elapsedMs, 1), validMs: measured(this.validMs, 1), ratio: elapsedMs > 0 ? measured(this.validMs / elapsedMs, 4) : 0, maxSampleGapMs: measured(Math.max(this.maxSampleGapMs, stale && sample ? now - sample.sampledAtMs : 0), 1), counterMs: Object.fromEntries(['received', 'decoded', 'videoPresent', 'callbacks', 'rendererSubmit'].map(key => [key, this.counterMs[key as Counter] ?? 0])), partial },
      network: { state: facts.networkState, rttMs: measured(stats?.networkRttMs), jitterMs: measured(stats?.networkJitterMs), packetLossRatio: this.validMs > 0 && this.delta.packetsReceived !== undefined ? measured(Math.max(0, this.packetsLostDelta) / Math.max(1, this.delta.packetsReceived + this.packetsLostDelta), 4) : undefined, bitrateKbps: this.delta.bytesReceived !== undefined && elapsedMs > 0 ? measured(this.delta.bytesReceived * 8 / elapsedMs) : undefined, jitterBufferMs: measured(stats?.jitterBufferMs), packetAgeMs: measured(stats?.packetAgeMs), packetsLostDelta: this.validMs > 0 ? this.packetsLostDelta : undefined, transportPath: sample?.selectedCandidatePair?.localCandidate?.candidateType, receiveArrival: this.arrival.payload() },
      // 健康桶保留连续事实；动作效果由状态事件记录，局部差分由累计值重建。
      audio: stats?.audioStats?.supported ? { ...compactAudio(stats, false), bufferRecoveryPhase: stats.audioStats.recoveryWindow ? undefined : facts.audioBufferRecovery?.phase, bufferRecoveryEffect: stats.audioStats.recoveryWindow ? undefined : facts.audioBufferRecovery?.effect } : compactAudio(stats, false),
      recovery: { cause: facts.recoveryCause, firstFrameStage: facts.firstFrameStage, presentationMilestone: facts.presentationMilestone, controlChannelState: facts.controlChannelState, controlChannelSendFailBurst: facts.controlChannelSendFailBurst, actionPending: facts.actionPending, totalFreezesDuration: measured(video?.totalFreezesDuration), decodeMs: this.delta.decoded ? measured(this.decodeTimeMs / this.delta.decoded) : undefined, processingMs: this.delta.decoded && this.processingDelayMs > 0 ? measured(this.processingDelayMs / this.delta.decoded) : undefined, nativeRecoveryGate: 'unsupported' },
      frameSupply: { rateScope: 'bucket', sourceFpsClock: facts.capabilities.sourceFpsClock, receivedFps: rate('received'), decodeFps: rate('decoded'), videoPresentFps: rate('videoPresent'), callbackFps: rate('callbacks'), rendererSubmitFps: rate('rendererSubmit'), delta: this.delta, totals, sourceWidth: stats?.hybridVideo ? stats.renderSourceWidth : (stats?.renderSourceWidth ?? video?.frameWidth), sourceHeight: stats?.hybridVideo ? stats.renderSourceHeight : (stats?.renderSourceHeight ?? video?.frameHeight), outputWidth: stats?.renderActualOutputWidth, outputHeight: stats?.renderActualOutputHeight, maxCallbackIntervalMs: measured(this.maxCallbackIntervalMs), maxPresentedFramesDelta: this.maxPresentedFramesDelta, trackingSource: facts.capabilities.trackingSource, windows: observation && !stats?.audioStats?.recoveryWindow ? compactWindows(observation) : undefined },
      renderer: { cause: stats?.renderCause, videoPresentAgeMs: measured(stats?.videoPresentAgeMs), submitAgeMs: measured(stats?.rendererSubmitAgeMs), submitAgeObservedAtMs: measured(stats?.rendererSubmitAgeObservedAtMs, 1), snapshotAgeMs: measured(stats?.rendererExecution?.snapshotAgeMs), maxSubmitAgeMs: measured(this.maxSubmitAgeMs), maxVideoPresentAgeMs: measured(this.maxVideoPresentAgeMs), ...(observation ? compactTimings(observation) : {}), screenPresentState: 'unavailable' },
      trace: healthTrace(trace),
    }
  }

  advance(endMs: number): void {
    this.startMs = endMs
    this.sampleCount = this.validSampleCount = this.validMs = this.maxSampleGapMs = 0
    this.maxCallbackIntervalMs = this.maxPresentedFramesDelta = this.maxSubmitAgeMs = this.maxVideoPresentAgeMs = 0
    this.packetsLostDelta = this.decodeTimeMs = this.processingDelayMs = 0
    this.delta = {}
    this.counterMs = {}
    this.resets.clear()
    this.arrival = new ArrivalWindow()
    this.firstSampleId = this.latest?.sample.sampleId
  }
}
