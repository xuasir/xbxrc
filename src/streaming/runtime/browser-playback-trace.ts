import type { BrowserTraceRecordOptions } from './browser-runtime-trace'
import type { Counter, Counters, PlaybackObservation, PlaybackTraceFacts } from './playback-health'
import { compactDecodedSupply, compactReceiveArrival, counterIdentity, COUNTERS, measured, observationIdentity, PlaybackHealthWindow, readCounters } from './playback-health'

interface Episode {
  id: string
  startedAtMs: number
  endAtMs: number
  reasons: Set<string>
  samples: number
  beforeMs: number
}

/** 观测生命周期：使用已有采样和 supervision tick；各缓冲与输出预算固定。 */
export function createBrowserPlaybackTrace(input: {
  enabled: () => boolean
  write: (event: string, payload: Record<string, unknown>, options?: BrowserTraceRecordOptions) => boolean
  facts: () => PlaybackTraceFacts
  trace: () => Record<string, unknown>
  now?: () => number
}) {
  const now = input.now ?? (() => performance.now())
  let active = false
  let startedAtMs = 0
  let nextHealthAtMs = 0
  let nextCheckpointAtMs = 0
  let window = new PlaybackHealthWindow()
  let latest: PlaybackObservation | undefined
  let collecting = false
  let collectingAtMs = 0
  let healthSequence = 0
  let lastSupplyAnomaly = ''
  let lastSupplyWindowEndMs = -Infinity
  let lastSupplyIdentity = ''
  let lastDecodedSupplyAtMs = -Infinity
  let lastDecodedSupplyIdentity = ''
  let lastFirstUploadIdentity = ''
  let observationEpoch = 0
  let healthRecords = 0
  let validRecords = 0
  let validMs = 0
  let totalWindowMs = 0
  let maxSampleGapMs = 0
  let resets = 0
  let lastManifest = ''
  let episode: Episode | undefined
  let episodeSequence = 0
  let lastEpisodeAtMs = -Infinity
  let anomalyBytes = 0
  let anomalyMinuteAtMs = 0
  let anomalyCount = 0
  let anomalyDurationMs = 0
  let symptomSinceMs: number | undefined
  let lastSymptomAtMs = 0
  const symptomReasons = new Set<string>()
  let suppressed = 0
  const ring: Array<Record<string, unknown>> = []
  const totals: Counters = {}
  const lastCounters = new Map<Counter, { identity: string, value: number }>()
  const encoder = new TextEncoder()

  function emit(event: string, payload: Record<string, unknown>, importance?: 'essential'): boolean {
    try {
      return input.write(event, {
        productionContractVersion: 1,
        observationEpoch,
        ...payload,
      }, {
        intervalManaged: true,
        importance,
      })
    }
    catch {
      suppressed++
      return false
    }
  }

  function manifest(reason: string): void {
    if (!active || !input.enabled())
      return
    const facts = input.facts()
    const profile = input.trace().profile
    const audioWindow = Boolean(latest?.stats.audioStats?.recoveryWindow)
    // 连续FPS估算保留在发布内容，能力身份由时钟/资格和内容目标决定。
    const { observedSourceFps: _observedSourceFps, ...capabilities } = facts.capabilities
    const stamp = JSON.stringify([facts.configuration, capabilities, profile, latest?.sample.peerGeneration, latest?.stats.statsVideoGeneration, latest?.stats.rendererGeneration, facts.visibility, audioWindow])
    if (stamp === lastManifest)
      return
    lastManifest = stamp
    emit('playbackObservationManifest', {
      reason,
      configuration: facts.configuration,
      capabilities: facts.capabilities,
      lifecyclePhase: facts.lifecyclePhase,
      visibility: facts.visibility,
      peerGeneration: latest?.sample.peerGeneration,
      videoGeneration: latest?.stats.statsVideoGeneration,
      rendererGeneration: latest?.stats.rendererGeneration,
      cadence: { collectionMs: 250, healthMs: 1000, checkpointMs: 30000, anomalyMs: 250, decodedSupplyMs: profile === 'production' && audioWindow ? 2000 : 1000 },
      clock: { monotonicMs: measured(now(), 1), wallTimeMs: Date.now(), timeOriginMs: measured(performance.timeOrigin, 1) },
    })
  }

  function publishHealth(at: number, partial = false, ending = false): void {
    // 运输压力取窗口入口快照；本轮入队峰值和最终计数继续由运输账本留证。
    const traceState = input.trace()
    const supply = latest?.stats.rendererDecodedFrameSupply
    const supplyIdentity = `${latest?.sample.peerGeneration}:${latest?.stats.rendererGeneration}:${latest?.stats.rendererExecution?.scope?.readerGeneration ?? supply?.readerGeneration}:${latest?.stats.rendererExecution?.renderEpoch}`
    // 音频完整窗加入生产健康后，Reader详情按2秒采样；1秒帧供给delta与异常证据继续推进。
    const supplyIntervalMs = traceState.profile === 'production' && latest?.stats.audioStats?.recoveryWindow ? 2000 : 1000
    if (supply && (supplyIdentity !== lastDecodedSupplyIdentity || at - lastDecodedSupplyAtMs >= supplyIntervalMs)) {
      if (emit('decodedFrameSupplyObserved', compactDecodedSupply(latest!.stats))) {
        lastDecodedSupplyAtMs = at
        lastDecodedSupplyIdentity = supplyIdentity
      }
    }
    if (supplyIdentity !== lastSupplyIdentity) {
      lastSupplyIdentity = supplyIdentity
      lastSupplyAnomaly = ''
      lastSupplyWindowEndMs = -Infinity
    }
    // 常规1Hz交付最早的闭合峰；结束时最多排空四个留存窗口。
    for (let index = 0; index < (ending ? 4 : 1); index++) {
      const peaks = supply?.diagnostics?.peaks
      const peak = peaks?.find(value => (value.closed || ending) && value.windowEndMs > lastSupplyWindowEndMs)
      const anomaly = peaks ? peak : supply?.diagnostics?.samples.at(-1)
      const stamp = `${supplyIdentity}:${anomaly?.sequence}`
      if (!anomaly || stamp === lastSupplyAnomaly)
        break
      const { mainThread, ...frame } = anomaly
      const main = mainThread ? { ...mainThread, observedAtEpochMs: measured(mainThread.observedAtEpochMs, 1), dispatchSpanMs: measured(mainThread.dispatchSpanMs), dispatchMaxMs: measured(mainThread.dispatchMaxMs), dispatchLowerBoundMs: measured(mainThread.dispatchLowerBoundMs), uncertaintyMs: measured(mainThread.uncertaintyMs), longTaskOverlapMs: measured(mainThread.longTaskOverlapMs), longTasks: mainThread.longTasks.map(t => ({ atMs: measured(t.atMs, 1), durationMs: measured(t.durationMs) })) } : undefined
      const completion = latest?.stats.rendererGpuTiming?.completion
      const payload = { phase: 'frameSupply', sampleId: latest?.sample.sampleId, rendererGeneration: latest?.stats.rendererGeneration, gpuTiming: { completion: completion ? { state: completion.state, insertionCpuMaxMs: measured(completion.insertionCpuMaxMs), failureReason: completion.failureReason, latest: completion.latest } : undefined }, decodedSupply: { invalidClockReasons: supply?.invalidClockReasons, supplyClock: supply?.clock, diagnostics: { count: supply?.diagnostics?.count, suppressed: supply?.diagnostics?.suppressed, taskState: supply?.diagnostics?.taskState, selection: peak ? 'windowPeak' : 'firstAnomaly', mainThread: main, lastAnomaly: { ...frame, atMs: measured(frame.atMs, 1), severityMs: measured(frame.severityMs), offsetMs: measured(frame.offsetMs), uncertaintyMs: measured(frame.uncertaintyMs), times: frame.times.map(value => measured(value, 1)), longTasks: frame.longTasks.slice(-2) } } } }
      let bytes = encoder.encode(JSON.stringify(payload)).byteLength + 512
      if (bytes > 2048) {
        // 预算紧张时保留峰值与资格，压缩任务详情和独立健康桶已有的GPU旁证。
        if (main)
          main.longTasks = []
        payload.decodedSupply.diagnostics.lastAnomaly.longTasks = []
        payload.gpuTiming.completion = undefined
        Object.assign(payload.decodedSupply.diagnostics, { detailsCompacted: true })
        bytes = encoder.encode(JSON.stringify(payload)).byteLength + 512
      }
      if (at - anomalyMinuteAtMs >= 60000) {
        anomalyMinuteAtMs = at
        anomalyBytes = 0
      }
      if (bytes <= 2048 && anomalyBytes + bytes <= 131072) {
        if (emit('browserPlaybackAnomalySample', payload)) {
          anomalyBytes += bytes
          lastSupplyAnomaly = stamp
          if (peak)
            lastSupplyWindowEndMs = peak.windowEndMs
        }
        else { break }
      }
      else {
        suppressed++
        break
      }
    }
    const payload = window.payload(at, input.facts(), ++healthSequence, traceState, partial, { pending: collecting, startedAtMs: collectingAtMs })
    const firstUpload = latest?.stats.rendererFirstUpload
    const firstUploadIdentity = firstUpload ? `${latest?.sample.peerGeneration}:${latest?.stats.rendererGeneration}:${firstUpload.contextEpoch}` : ''
    if (firstUpload && firstUploadIdentity !== lastFirstUploadIdentity
      && emit('rendererFirstUploadObserved', { rendererGeneration: latest?.stats.rendererGeneration, firstUpload: Object.fromEntries(Object.entries(firstUpload).map(([key, value]) => [key, typeof value === 'number' ? measured(value) : value])) })) {
      lastFirstUploadIdentity = firstUploadIdentity
    }
    const coverage = payload.coverage as { validMs: number, elapsedMs: number, ratio: number }
    if (emit('browserPlaybackHealthObserved', payload)) {
      healthRecords++
      if (coverage.ratio >= 0.9)
        validRecords++
    }
    validMs += coverage.validMs
    totalWindowMs += coverage.elapsedMs
    maxSampleGapMs = Math.max(maxSampleGapMs, Number((payload.coverage as Record<string, unknown>).maxSampleGapMs) || 0)
    window.advance((payload.window as { endMs: number }).endMs)
  }

  function summary(ended: boolean, reason: string): void {
    const at = now()
    emit('playbackSessionSummary', {
      ended,
      reason,
      durationMs: measured(at - startedAtMs, 1),
      healthSequence,
      totals: { ...totals },
      coverage: { healthRecords, mediaValidRecords: validRecords, expectedHealthRecords: Math.floor((at - startedAtMs) / 1000), elapsedMs: measured(totalWindowMs, 1), validMs: measured(validMs, 1), ratio: totalWindowMs > 0 ? measured(validMs / totalWindowMs, 4) : 0, maxSampleGapMs: measured(maxSampleGapMs, 1), resetCount: resets },
      anomalies: { count: anomalyCount, active: symptomSinceMs !== undefined, durationMs: measured(anomalyDurationMs + (symptomSinceMs === undefined ? 0 : at - symptomSinceMs), 1), suppressed, bytes: anomalyBytes },
      trace: input.trace(),
      cleanupState: ended ? 'stopping' : 'running',
    }, ended ? 'essential' : undefined)
  }

  function compactSample(observation: PlaybackObservation): Record<string, unknown> {
    const { sample, stats } = observation
    return {
      sampleId: sample.sampleId,
      sampledAtMs: measured(sample.sampledAtMs, 1),
      peerGeneration: sample.peerGeneration,
      videoGeneration: stats.statsVideoGeneration,
      rendererGeneration: stats.rendererGeneration,
      observationState: stats.statsObservationState,
      receivedFps: measured(stats.inboundVideoFps),
      decodeFps: measured(stats.decodeFps),
      videoPresentFps: measured(stats.videoPresentFps),
      callbackFps: measured(stats.callbackFps),
      rendererSubmitFps: measured(stats.rendererSubmitFps),
      rttMs: measured(stats.networkRttMs),
      jitterMs: measured(stats.networkJitterMs),
      lossRatio: measured(stats.networkPacketLossRatio, 4),
      uploadMs: measured(stats.renderUploadDurationMsAvg),
      drawMs: measured(stats.renderDrawDurationMsAvg),
      gpuMs: measured(stats.rendererGpuTiming?.duration.p99Ms),
      submitAgeMs: measured(stats.rendererSubmitAgeMs),
      submitAgeObservedAtMs: measured(stats.rendererSubmitAgeObservedAtMs, 1),
      snapshotAgeMs: measured(stats.rendererExecution?.snapshotAgeMs),
      mediaAge: stats.rendererDecodedFrameSupply?.mediaAge ? { state: stats.rendererDecodedFrameSupply.mediaAge.state, lowerBoundMs: measured(stats.rendererDecodedFrameSupply.mediaAge.lowerBoundMs), catchup: stats.rendererDecodedFrameSupply.mediaAge.catchup, observedAtMs: measured(stats.rendererDecodedFrameSupply.mediaAge.observedAtMs, 1) } : undefined,
      videoPresentAgeMs: measured(stats.videoPresentAgeMs),
      freezeCount: sample.inboundVideo?.freezeCount,
      framesDropped: sample.inboundVideo?.framesDropped,
      callbackGapMs: measured(stats.maxCallbackIntervalMs),
      receiveArrival: compactReceiveArrival(sample.receiveArrival),
    }
  }

  function emitAnomalySample(sample: Record<string, unknown>, phase: 'before' | 'after'): void {
    if (!episode)
      return
    const payload = { ...sample, episodeId: episode.id, phase }
    const bytes = encoder.encode(JSON.stringify(payload)).byteLength + 512
    if (bytes > 2048 || anomalyBytes + bytes > 131072) {
      suppressed++
      return
    }
    if (emit('browserPlaybackAnomalySample', payload)) {
      anomalyBytes += bytes
      episode.samples++
    }
  }

  function finishEpisode(reason: string): void {
    if (!episode)
      return
    const duration = Math.max(0, now() - episode.startedAtMs)
    emit('browserPlaybackAnomalyObserved', { episodeId: episode.id, phase: 'windowEnd', reason, reasons: [...episode.reasons], durationMs: measured(duration, 1), sampleCount: episode.samples, coverage: { beforeMs: episode.beforeMs, afterMs: measured(Math.min(10000, duration), 1), partial: now() < episode.endAtMs } })
    episode = undefined
  }

  function trigger(reason: string): void {
    if (!active || !input.enabled())
      return
    const at = now()
    lastSymptomAtMs = at
    if (symptomSinceMs === undefined) {
      symptomSinceMs = at
      anomalyCount++
      symptomReasons.clear()
      emit('browserPlaybackAnomalyObserved', { phase: 'start', episodeId: `${++episodeSequence}`, reason, expectedFps: measured(input.facts().expectedFps) })
    }
    if (!symptomReasons.has(reason)) {
      symptomReasons.add(reason)
      if (symptomReasons.size > 1)
        emit('browserPlaybackAnomalyObserved', { phase: 'upgrade', episodeId: `${episodeSequence}`, reason, reasons: [...symptomReasons] })
    }
    if (episode) {
      episode.reasons.add(reason)
      return
    }
    if (at - lastEpisodeAtMs < 60000) {
      suppressed++
      return
    }
    if (at - anomalyMinuteAtMs >= 60000) {
      anomalyMinuteAtMs = at
      anomalyBytes = 0
    }
    lastEpisodeAtMs = at
    const before = ring.filter(sample => typeof sample.sampledAtMs === 'number' && sample.sampledAtMs >= at - 5000)
    episode = { id: `${episodeSequence}`, startedAtMs: at, endAtMs: at + 10000, reasons: new Set(symptomReasons), samples: 0, beforeMs: before.length ? measured(at - Number(before[0]!.sampledAtMs), 1)! : 0 }
    emit('browserPlaybackAnomalyObserved', { episodeId: episode.id, phase: 'windowStart', reason, expectedFps: measured(input.facts().expectedFps), beforeMs: 5000, afterMs: 10000 })
    before.forEach(sample => emitAnomalySample(sample, 'before'))
  }

  function closeSymptom(reason: string): void {
    if (symptomSinceMs === undefined)
      return
    const durationMs = now() - symptomSinceMs
    anomalyDurationMs += durationMs
    emit('browserPlaybackAnomalyObserved', { episodeId: `${episodeSequence}`, phase: 'end', reason, durationMs: measured(durationMs, 1), reasons: [...symptomReasons] })
    symptomSinceMs = undefined
  }

  function observe(observation: PlaybackObservation): void {
    if (!active || !input.enabled() || observation.sample.sampleId === latest?.sample.sampleId)
      return
    const at = observation.sample.sampledAtMs
    const previous = latest
    if (previous && observationIdentity(previous) !== observationIdentity(observation)) {
      resets++
      finishEpisode('generationReset')
      ring.length = 0
    }
    const counters = readCounters(observation)
    for (const counter of COUNTERS) {
      const value = counters[counter]
      if (value === undefined)
        continue
      const identity = counterIdentity(counter, observation)
      const before = lastCounters.get(counter)
      totals[counter] = (totals[counter] ?? 0) + (before?.identity === identity && value >= before.value ? value - before.value : Math.max(0, value))
      lastCounters.set(counter, { identity, value })
    }
    latest = observation
    window.observe(observation)
    manifest('capabilityChanged')
    const sample = compactSample(observation)
    // 保留60份前后样本，接收事实扩展后的单样本预算为1400B，连同运输余量仍在2048B内。
    if (encoder.encode(JSON.stringify(sample)).byteLength <= 1400) {
      ring.push(sample)
      if (ring.length > 60)
        ring.shift()
    }
    const existingEpisode = episode
    if (existingEpisode && at <= existingEpisode.endAtMs)
      emitAnomalySample(sample, 'after')
    if (existingEpisode && at >= existingEpisode.endAtMs)
      finishEpisode('completed')
    const short = observation.stats.browserStatsWindows?.short
    const facts = input.facts()
    const sourceKnown = facts.capabilities.sourceCadenceState === 'known'
    const arrival = observation.sample.receiveArrival
    if (observation.sample.connectionState === 'connected' && ((arrival?.videoIdleMs ?? 0) >= 200 || (arrival?.inboundIdleMs ?? 0) >= 200))
      trigger('arrivalGap')
    const target = Math.min(facts.expectedFps, observation.stats.rendererTargetFps ?? Infinity)
    if (sourceKnown && (short?.durationMs ?? 0) >= 2700 && (short?.receivedCoverageMs ?? 0) >= 2700
      && (short?.inboundFpsAvg ?? Infinity) < target * 0.9) {
      trigger('supplyDeficit')
    }
    const localTarget = Math.min(target, short?.inboundFpsAvg ?? target)
    const localQualified = sourceKnown || ((short?.receivedCoverageMs ?? 0) >= 2700 && short?.inboundFpsAvg !== undefined)
    if (localQualified && (short?.durationMs ?? 0) >= 2700 && (short?.rendererCoverageMs ?? 0) >= 2700
      && (short?.rendererSubmitFpsAvg ?? Infinity) < localTarget * 0.9) {
      trigger('supplyDeficit')
    }
    if (previous && (observation.sample.inboundVideo?.freezeCount ?? 0) > (previous.sample.inboundVideo?.freezeCount ?? 0))
      trigger('freeze')
    if (previous && (observation.stats.rendererSubmitFailureCount ?? 0) > (previous.stats.rendererSubmitFailureCount ?? 0))
      trigger('submitFailed')
    if ((observation.stats.maxCallbackIntervalMs ?? 0) > 100)
      trigger('callbackGap')
    if ((observation.stats.rendererSubmitAgeMs ?? 0) > 100)
      trigger('submitDelayed')
    if (at >= nextHealthAtMs && (window.startMs === undefined || at - window.startMs >= 750)) {
      publishHealth(at)
      while (nextHealthAtMs <= at) nextHealthAtMs += 1000
    }
  }

  function tick(): void {
    if (!active || !input.enabled())
      return
    const at = now()
    if (episode && at >= episode.endAtMs)
      finishEpisode('completed')
    if (at >= nextHealthAtMs && (!latest || at - latest.sample.sampledAtMs > 1000 || (collecting && at >= nextHealthAtMs + 250))) {
      // 健康发布逾期保留心跳；采样告警由样本年龄和实际在途耗时决定。
      const samplingUnavailable = !latest || at - latest.sample.sampledAtMs > 1000 || (collecting && at - collectingAtMs > 1000)
      const facts = input.facts()
      publishHealth(at, true)
      while (nextHealthAtMs <= at) nextHealthAtMs += 1000
      if (samplingUnavailable && (facts.lifecyclePhase === 'connected' || latest?.sample.connectionState === 'connected'))
        trigger('samplingUnavailable')
    }
    if (symptomSinceMs !== undefined && at - lastSymptomAtMs > 1000)
      closeSymptom('recovered')
    if (at >= nextCheckpointAtMs) {
      summary(false, 'checkpoint')
      nextCheckpointAtMs = at + 30000
    }
  }

  return {
    begin(): void {
      if (active)
        this.end('superseded')
      active = true
      observationEpoch++
      startedAtMs = now()
      nextHealthAtMs = startedAtMs + 1000
      nextCheckpointAtMs = startedAtMs + 30000
      window = new PlaybackHealthWindow()
      latest = undefined
      healthSequence = healthRecords = validRecords = validMs = totalWindowMs = maxSampleGapMs = resets = 0
      lastSupplyAnomaly = ''
      lastSupplyIdentity = ''
      lastSupplyWindowEndMs = -Infinity
      lastDecodedSupplyAtMs = -Infinity
      lastDecodedSupplyIdentity = ''
      lastFirstUploadIdentity = ''
      ring.length = 0
      lastCounters.clear()
      COUNTERS.forEach(counter => delete totals[counter])
      lastManifest = ''
      episode = undefined
      symptomSinceMs = undefined
      symptomReasons.clear()
      collecting = false
      episodeSequence = anomalyCount = anomalyDurationMs = suppressed = anomalyBytes = 0
      lastEpisodeAtMs = -Infinity
      anomalyMinuteAtMs = startedAtMs
      manifest('initial')
    },
    observe,
    collectionState(state: { pending: boolean, startedAtMs: number }): void {
      collecting = state.pending
      collectingAtMs = state.startedAtMs
      if (collecting)
        tick()
    },
    tick,
    trigger,
    manifest,
    end(reason = 'sessionEnded'): void {
      if (!active)
        return
      if (input.enabled()) {
        const pendingPeak = latest?.stats.rendererDecodedFrameSupply?.diagnostics?.peaks?.some(value => value.windowEndMs > lastSupplyWindowEndMs)
        if (window.sampleCount > 0 || now() - (window.startMs ?? now()) > 0 || pendingPeak)
          publishHealth(now(), true, true)
        finishEpisode(reason)
        closeSymptom(reason)
        summary(true, reason)
      }
      active = false
      ring.length = 0
    },
    snapshot: () => ({ active, ringSamples: ring.length, healthSequence, healthRecords, episodeActive: episode !== undefined, anomalyBytes, suppressed, collecting, collectionAgeMs: collecting ? measured(now() - collectingAtMs) : undefined }),
  }
}
