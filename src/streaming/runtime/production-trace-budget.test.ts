import type { RuntimeTraceRecordEventParams } from '@shared/rpc/runtimeTrace'
import { readFileSync, writeFileSync } from 'node:fs'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { inputUiTrace } from '../../navigation/core/input-trace'
import { BrowserReceiveArrivalProjection } from '../../player/app/stats/browser-arrival'
import { productionTraceEvents } from '../../shared/diagnostics/production-trace-contract'
import { createRuntimeTraceTransport } from '../../shared/diagnostics/runtime-trace-transport'
import { LatencyWindow } from '../../shared/latency-window'
import { facts, observation } from './__fixtures__/playback'
import { createBrowserPlaybackTrace } from './browser-playback-trace'
import { createBrowserRuntimeTrace } from './browser-runtime-trace'
import { compactAudioBufferObservation, compactAudioBufferRecovery } from './playback-health'

const encoder = new TextEncoder()
function writerRow(params: RuntimeTraceRecordEventParams, sequence: number) {
  return { schemaVersion: 3, seq: sequence, traceRunId: '1794116093651-10000', tsMs: 1794116093651 + Number((params.payload as any).observedAtMs), traceMode: 'production', traceProfile: 'production', domain: 'streaming-runtime-host', ...params }
}
afterEach(() => vi.restoreAllMocks())

describe('production trace full-path budgets', () => {
  it('publishes complete 30min health and sustained anomaly payloads within JSONL and cost budgets', async () => {
    let at = 0
    vi.spyOn(performance, 'now').mockImplementation(() => at)
    const rows: Array<ReturnType<typeof writerRow>> = []
    const producer = createBrowserRuntimeTrace({
      context: () => ({
        sessionId: '12345678-1234-1234-1234-123456789012',
        runtimeGeneration: 123,
        clientGeneration: 123,
      }),
      transport: createRuntimeTraceTransport({
        batchDelayMs: 0,
        writeBatch: async ({ records }) => ({ results: records.map((params) => {
          rows.push(writerRow(params, rows.length + 1))
          return { accepted: true, disposition: 'enqueued' as const }
        }) }),
      }),
    })
    producer.configure('production')
    const durations: number[] = []
    const timer = new LatencyWindow()
    for (let i = 0; i < 256; i++) timer.record(0.5 + i / 256)
    const distribution = timer.snapshot()
    const timing = { duration: distribution, upload: distribution, submit: distribution, interval: distribution, receiveToSubmit: distribution, readToSubmit: distribution }
    const lastRegression: [number, number, number] = [109000, 1790016667, 1790000000]
    const timestampOrder = { checked: 108000, duplicates: 2, regressions: 1, maxRegressionUs: 16667, lastRegression }
    const decodedSupply = {
      schemaVersion: 1 as const,
      readerGeneration: 3,
      clockDomain: 'performanceEpoch' as const,
      observedAtMs: 1800000,
      receivedMessages: 108000,
      deliveredFrames: 107000,
      staleFrameDropCount: 1000,
      invalidClockCount: 0,
      unknownClockCount: 3,
      adjustedClockCount: 400,
      clock: { state: 'calibrated' as const, samples: 360, rejected: 2, offsetMs: -100.125, uncertaintyMs: 2.5, ageMs: 4999 },
      ackDeliveryStatus: 'uncertaintyClamped' as const,
      framePixelFormat: 'NV12' as const,
      frameTimestampUs: 1800000000,
      timestampOrder,
      frameDurationUs: 16667,
      budgetQualification: { source: 'timestamp' as const, samples: 8, qualified: true },
      mediaAge: { state: 'relative' as const, lowerBoundMs: 200, catchup: true, observedAtMs: 1800000 },
      mediaAgeDropCount: 500,
      invalidClockReasons: { outsideCalibration: 1, workerOrderOrNonFinite: 1 },
      diagnostics: { count: 10000, suppressed: 8200, taskState: 'observing' as const, samples: [{ sequence: 1, atMs: 1800000, startup: false, reasons: ['readWait', 'receiveGap', 'transfer'], times: [1794285000000, 1794285000050, 1794285000051, 1794285000070, 1794285000071, 1794285000072, 1794285000073], offsetMs: -100.125, uncertaintyMs: 2.5, longTasks: [{ atMs: 1794285000000, durationMs: 55 }] }] },
      deliveryBudgetMs: 50,
      workerReadFrames: 110000,
      workerSentFrames: 108000,
      workerOverwriteCount: 2000,
      workerAckCount: 107999,
      lastReadSequence: 110000,
      receiveAgeMs: 100,
      workerObservationAgeMs: 1800000,
      timing: { readWait: distribution, pendingWait: distribution, transfer: distribution, consume: distribution, receiveInterval: distribution, ackRoundTrip: distribution, ackDelivery: distribution },
    }
    const backend = { writtenRows: 500000, writtenBytes: 16777216, flushedSequence: 500000, sequence: 500001, ioFailures: 0, pendingRows: 1, pendingBytes: 4096, peakPendingRows: 8192, peakPendingBytes: 8388608, essentialDropped: 0, keyDropped: 0, debugDropped: 0, rawDropped: 0, oversizedDropped: 0, configurationDropped: 0, ioDropped: 0 }
    const audioFacts = { ...facts, audioBufferRecovery: { phase: 'catchingUp', generation: 1, effect: 'degraded', reason: 'hintActive', attemptCount: 3, retryArmed: false, cooldownRemainingMs: 0 } }
    const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => audioFacts, trace: () => ({ ...producer.snapshot(), backend, backendSampleAgeMs: 29000 }), write: (event, payload, options) => producer.record(event, payload, options) })
    trace.begin()
    const arrival = new BrowserReceiveArrivalProjection()
    for (at = 0; at <= 1800000; at += 250) {
      decodedSupply.diagnostics.samples[0]!.sequence = Math.floor(at / 1000)
      const current = observation(at, { rendererTiming: timing, rendererDecodedFrameSupply: decodedSupply, rendererFrameSource: 'worker', rendererPlan: { programKey: 'main:usm:1to1:deb1:col0', passes: 1, uploadStrategy: 'texImage2D', cachedPrograms: 1, programCompilations: 1, intermediateTarget: { precision: 'none', width: 0, height: 0, allocatedBytes: 0 } }, rendererGpuTiming: { source: 'EXT_disjoint_timer_query_webgl2', scope: 'glCommandRange', stage: 'full', state: 'ready', queryCount: 108000, disjointCount: 0, duration: distribution, completion: { source: 'webglFenceCompletionBounds', state: 'ready', fenceCount: 0, completed: 1800, timeouts: 0, insertionCpuMaxMs: 1, latest: { submittedAtMs: 1799000, insertedAtMs: 1799001, observedAtMs: 1799005, lowerBoundMs: 0, upperBoundMs: 5, polls: 1 }, upperBound: distribution } }, browserStatsWindows: { short: { sampleCount: 12, durationMs: 3000, inboundFpsAvg: 60, decodeFpsAvg: 60, videoPresentFpsAvg: 60, callbackFpsAvg: 60, rendererSubmitFpsAvg: 60, receivedCoverageMs: 3000, decodeCoverageMs: 3000, videoCoverageMs: 3000, callbackCoverageMs: 3000, rendererCoverageMs: 3000 }, long: { sampleCount: 60, durationMs: 15000, inboundFpsAvg: 60, decodeFpsAvg: 60, videoPresentFpsAvg: 60, callbackFpsAvg: 60, rendererSubmitFpsAvg: 60, receivedCoverageMs: 15000, decodeCoverageMs: 15000, videoCoverageMs: 15000, callbackCoverageMs: 15000, rendererCoverageMs: 15000 } }, maxCallbackIntervalMs: at >= 900000 ? 150 : 16.67, renderCause: 'healthy', videoPresentAgeMs: 5, rendererSubmitAgeMs: 5, renderDrawDurationMsAvg: 1, renderUploadDurationMsAvg: 0.5 })
      current.stats.rendererPlan!.videoImportY = 'sample'
      Object.assign(current.stats.rendererGpuTiming!.completion!.latest!, { generation: 123, sampleId: 1800, submission: 108000, videoGeneration: 123, frameSequence: 108000, requestedAtMs: 1799000, insertionDispatchMs: 1, pollDispatchMaxMs: 1, outcome: 'completed' })
      current.stats.rendererAdmission = { policy: 'gpu-pressure', mode: 'pressure', reason: 'gpuPressure', generation: 123, sourcePeriodMs: 16.67, periodSource: 'media', admitted: 108000, pressureDrops: Math.floor(at / 1000), staleDrops: Math.floor(at / 2000), identityDrops: 10, transitions: 100 }
      current.sample.delta = { ...current.sample.delta, totalProcessingDelayDelta: 0.045 }
      current.stats.audioStats = { supported: true, sampledAtMs: at, coverageMs: 250, progressObserved: true, jitterBufferMs: 170.25, jitterBufferTargetMs: 100, jitterBufferMinimumMs: 100, samplesPerSecond: 48000, concealedRatio: 0, packetsReceivedTotal: 90000, samplesReceivedTotal: 86400000, concealedSamplesTotal: 20000, insertedSamplesTotal: 500, removedSamplesTotal: 10000, insertedSamplesDelta: 0, removedSamplesDelta: 0, playoutEstimateState: 'unavailable', recoveryWindow: { coverageMs: 1008, sampleCount: 4, maxSampleGapMs: 253, concealedRatio: 0.0018, maxConcealedRatio: 0.0072 } }
      current.stats.statsSampledAtMs = at
      current.stats.rendererSubmitAgeObservedAtMs = at - 10
      current.stats.rendererBurstDropCount = Math.floor(at / 1000)
      current.stats.rendererExecution = { mode: 'worker-direct', state: 'ready', observedAtMs: at - 10, snapshotAgeMs: 10 }
      current.stats.audioPlayback = { generation: 1, observedAtMs: at, state: 'ready', route: 'direct', trackState: 'live', trackMuted: false, intentionallySilent: false, recoveryAttempts: 0 }
      current.sample.inboundAudio = { id: 'audio', packetsReceived: Math.round(at / 20), lastPacketReceivedTimestamp: performance.timeOrigin + Math.max(0, at - 10) }
      current.sample.inboundVideo!.lastPacketReceivedTimestamp = performance.timeOrigin + Math.max(0, at - 5)
      current.sample.transport = { id: 'transport', selectedCandidatePairId: 'pair', packetsReceived: current.sample.inboundVideo!.packetsReceived! + Math.round(at / 20), bytesReceived: current.sample.inboundVideo!.bytesReceived! + at * 4, bytesSent: at + 10000 }
      current.sample.selectedCandidatePair = { id: 'pair', lastPacketReceivedTimestamp: performance.timeOrigin + Math.max(0, at - 5) }
      current.sample.receiveArrival = arrival.observe(current.sample)
      current.stats.rendererFirstUpload = { contextEpoch: 1, sequence: 1, startedAtMs: 0, state: 'completed', texImageMs: 200, errorCheckMs: 206 }
      const start = process.hrtime.bigint()
      trace.observe(current)
      trace.tick()
      if (at > 0 && at % 3000 === 0) {
        const action = at % 6000 === 0
        producer.record('audioPlaybackStateObserved', { ...compactAudioBufferObservation(current.stats, action ? 'action' : 'decision'), ...compactAudioBufferRecovery({ ...audioFacts.audioBufferRecovery, reason: 'audioObservationUnavailable' }), audioGeneration: 1000, bufferHintSupported: true, ...(action ? { bufferAction: 'restore', bufferActionId: 1000, bufferHintTargetMs: 4000.25, bufferHintPreviousTargetMs: 40, bufferActionResult: 'applied' } : {}) })
      }
      if (at > 0 && at % 1000 === 0)
        durations.push(Number(process.hrtime.bigint() - start) / 1e6)
      expect(trace.snapshot().ringSamples).toBeLessThanOrEqual(60)
      // 每个250ms源采样窗口内排空零延迟RPC，避免把微任务积压伪装成持续压力。
      await producer.flush()
    }
    trace.end('sessionEnded')
    await producer.flush()
    const health = rows.filter(row => row.event === 'browserPlaybackHealthObserved')
    const audioRows = rows.filter(row => row.event === 'audioPlaybackStateObserved')
    const decodedSupplyRows = rows.filter(row => row.event === 'decodedFrameSupplyObserved')
    expect(decodedSupplyRows).toHaveLength(900)
    expect(decodedSupplyRows[0]?.payload).toMatchObject({ decodedSupply: { readerGeneration: 3, timestampOrder } })
    expect(rows.find(row => row.event === 'playbackObservationManifest' && (row.payload as any).peerGeneration === 1)?.payload).toMatchObject({ cadence: { healthMs: 1000, decodedSupplyMs: 2000 } })
    expect(audioRows).toHaveLength(600)
    expect(audioRows.find(row => (row.payload as any).bufferAction)?.payload).toMatchObject({ bufferAction: 'restore', bufferHintTargetMs: 4000.25, bufferHintPreviousTargetMs: 40, bufferRecoveryReason: 'audioObservationUnavailable', bufferAttemptCount: 3 })
    expect(audioRows.find(row => !(row.payload as any).bufferAction)?.payload).toMatchObject({ audioStats: { recoveryWindow: { coverageMs: 1008, sampleCount: 4, maxSampleGapMs: 253, concealedRatio: 0.0018, maxConcealedRatio: 0.0072 } } })
    expect(health.length, JSON.stringify(producer.snapshot())).toBeGreaterThanOrEqual(1800)
    expect(rows.filter(row => row.event === 'rendererFirstUploadObserved')).toHaveLength(1)
    expect(health.find(row => (row.payload as any).network.receiveArrival?.coverageMs === 1000)?.payload).toMatchObject({ network: { receiveArrival: { coverageMs: 1000, packetDeltas: [3000, 50, 3050], byteDeltas: [2404000, 1000], packetAgeMaxMs: [5, 10, 5] } } })
    expect(rows.some(row => row.event === 'browserPlaybackAnomalySample' && (row.payload as any).receiveArrival)).toBe(true)
    expect(health.find(row => (row.payload as any).window.elapsedMs >= 1000)?.payload).toMatchObject({ audio: { state: 'ready', audioStats: { samplesReceivedTotal: 86400000, concealedSamplesTotal: 20000, recoveryWindow: { coverageMs: 1008, maxConcealedRatio: 0.0072 } } }, frameSupply: { rateScope: 'bucket', receivedFps: 60, decodeFps: 60, rendererSubmitFps: 60 }, renderer: { timing: { duration: { p95Ms: expect.any(Number) }, interval: { p99Ms: expect.any(Number) } } } })
    for (const row of rows) {
      const descriptor = productionTraceEvents.find(item => item.event === row.event)!
      expect(encoder.encode(`${JSON.stringify(row)}\n`).length, row.event).toBeLessThanOrEqual(descriptor.maxRowBytes)
    }
    expect(producer.snapshot()).toMatchObject({ dropped: 0, producerRowOversized: 0, ipcFailed: 0, inFlight: 0, pending: 0 })
    const supplySample = rows.find(row => row.event === 'browserPlaybackAnomalySample' && (row.payload as any).phase === 'frameSupply')
    expect(health.find(row => (row.payload as any).window.elapsedMs >= 1000)?.payload).toMatchObject({ renderer: { plan: { importY: 'sample' }, admission: ['pressure', 'gpuPressure', 123, 16.67, 108000, 1, 0, 10] }, frameSupply: { delta: { pressureDrops: 1, candidateStaleDrops: 0, identityDrops: 0 } } })
    expect((supplySample?.payload as any).gpuTiming.completion.latest).toMatchObject({ submittedAtMs: 1799000, insertedAtMs: 1799001, observedAtMs: 1799005, generation: 123, sampleId: 1800, submission: 108000, frameSequence: 108000, insertionDispatchMs: 1, pollDispatchMaxMs: 1, outcome: 'completed' })
    const normal = rows.filter(row => !row.event.startsWith('browserPlaybackAnomaly'))
    const normalBytesPerMinute = normal.reduce((sum, row) => sum + encoder.encode(`${JSON.stringify(row)}\n`).length, 0) / 30
    expect(normalBytesPerMinute).toBeLessThanOrEqual(327680)
    const anomalyBytes = rows.filter(row => row.event === 'browserPlaybackAnomalySample').reduce((sum, row) => sum + encoder.encode(`${JSON.stringify(row)}\n`).length, 0)
    const anomalyMinutes = new Map<number, number>()
    for (const row of rows.filter(row => row.event === 'browserPlaybackAnomalySample')) {
      const minute = Math.floor((row.tsMs - 1794116093651) / 60000)
      anomalyMinutes.set(minute, (anomalyMinutes.get(minute) ?? 0) + encoder.encode(`${JSON.stringify(row)}\n`).length)
    }
    const maxAnomalyBytesPerMinute = Math.max(...anomalyMinutes.values())
    expect(maxAnomalyBytesPerMinute).toBeLessThanOrEqual(131072)
    durations.sort((a, b) => a - b)
    const p95Ms = durations[Math.ceil(durations.length * 0.95) - 1]!
    // 成本门由独立 runner 执行；全量功能测试并发时继续验证全部硬字节与覆盖预算。
    if (process.env.PRODUCTION_TRACE_VERIFY_COST === '1')
      expect(p95Ms).toBeLessThanOrEqual(0.5)
    if (process.env.PRODUCTION_TRACE_METRICS_PATH)
      writeFileSync(process.env.PRODUCTION_TRACE_METRICS_PATH, `${JSON.stringify({ healthRecords: health.length, audioRecords: audioRows.length, decodedSupplyRecords: decodedSupplyRows.length, maxAudioRowBytes: Math.max(...audioRows.map(row => encoder.encode(`${JSON.stringify(row)}\n`).length)), normalBytesPerMinute, anomalyBytes, anomalyBytesPerMinute: maxAnomalyBytesPerMinute, healthEncodingP95Ms: p95Ms, maxHealthRowBytes: Math.max(...health.map(row => encoder.encode(`${JSON.stringify(row)}\n`).length)), producer: producer.snapshot() }, null, 2)}\n`)
    if (process.env.PRODUCTION_TRACE_FIXTURE_PATH)
      writeFileSync(process.env.PRODUCTION_TRACE_FIXTURE_PATH, `${rows.map(row => JSON.stringify(row)).join('\n')}\n`)
  })

  it('keeps menu health at 1Hz through the actual producer under continuous navigation and confirmations', async () => {
    let at = 0
    vi.spyOn(performance, 'now').mockImplementation(() => at)
    const rows: Array<ReturnType<typeof writerRow>> = []
    const producer = createBrowserRuntimeTrace({
      context: () => ({
        sessionId: '12345678-1234-1234-1234-123456789012',
        runtimeGeneration: 123,
        clientGeneration: 123,
      }),
      transport: createRuntimeTraceTransport({
        batchDelayMs: 0,
        writeBatch: async ({ records }) => ({ results: records.map((params) => {
          rows.push(writerRow(params, rows.length + 1))
          return { accepted: true, disposition: 'enqueued' as const }
        }) }),
      }),
    })
    producer.configure('production')
    const dispose = inputUiTrace.attach({ enabled: () => true, write: (event, payload, essential) => producer.record(event, payload, { intervalManaged: true, importance: essential ? 'essential' : undefined }), input: () => ({ owner: 'ui', backend: 'browser', activeDeviceId: 'private-device', exclusiveCapture: false, sampling: { sampledAtMs: at, windowStartedAtMs: at - 853.3, firstPollSequence: Math.floor(at * 0.3) - 256, pollCount: Math.floor(at * 0.3), pollingHz: 300, publishedHz: 40, gap: { retained: 256, p95Ms: 4, p99Ms: 10, maxMs: 25 } } }), anomaly: () => {} })
    try {
      inputUiTrace.scope('stream.diagnostics-menu-sheet', true)
      inputUiTrace.navigationState('stream.diagnostics-menu-sheet')
      for (let second = 1; second <= 1800; second++) {
        at = second * 1000
        for (let i = 0; i < 100; i++) inputUiTrace.withIntent('down', 'gamepad', () => inputUiTrace.navigationResult('down', true))
        for (let i = 0; i < 10; i++) inputUiTrace.withIntent('action', 'gamepad', () => inputUiTrace.activation('gamepad', 'fullscreen', undefined, () => inputUiTrace.result('operationCompleted')))
        inputUiTrace.tick()
        await producer.flush()
      }
      const health = rows.filter(row => row.event === 'inputUiHealthObserved')
      expect(health).toHaveLength(1800)
      expect(health.at(-1)?.payload).toMatchObject({ projection: 'compact', pollWindow: { endedAtMs: 1800000, firstSequence: 539744, lastSequence: 540000 } })
      expect(producer.snapshot().producerRowOversized).toBe(0)
      expect(health.every(row => encoder.encode(`${JSON.stringify(row)}\n`).length <= 1024)).toBe(true)
      expect(rows.reduce((sum, row) => sum + encoder.encode(`${JSON.stringify(row)}\n`).length, 0) / 30).toBeLessThanOrEqual(65536)
      expect(inputUiTrace.snapshot().coalesced).toBeGreaterThan(0)
      expect(JSON.stringify(rows)).not.toContain('private-device')
      if (process.env.PRODUCTION_TRACE_METRICS_PATH) {
        const file = process.env.PRODUCTION_TRACE_METRICS_PATH
        const metrics = JSON.parse(readFileSync(file, 'utf8'))
        metrics.input = { healthRecords: health.length, bytesPerMinute: rows.reduce((sum, row) => sum + encoder.encode(`${JSON.stringify(row)}\n`).length, 0) / 30, maxHealthRowBytes: Math.max(...health.map(row => encoder.encode(`${JSON.stringify(row)}\n`).length)), coalesced: inputUiTrace.snapshot().coalesced, producer: producer.snapshot() }
        writeFileSync(file, `${JSON.stringify(metrics, null, 2)}\n`)
      }
    }
    finally {
      inputUiTrace.scope('stream.diagnostics-menu-sheet', false, true)
      dispose()
    }
  })

  it('keeps pure-native layered static + 1Hz dynamic traces within 4096B per-row and per-minute budgets', () => {
    const NATIVE_MAX_ROW_BYTES = 4096
    const sessionId = '12345678-1234-1234-1234-123456789012'
    const baseTs = 1794116093651
    const nativeRows: Array<Record<string, unknown>> = []

    // 1. 静态层：启动时写入一次
    nativeRows.push({
      schemaVersion: 3,
      seq: 1,
      traceRunId: '1794116093651-native',
      tsMs: baseTs,
      traceProfile: 'production',
      dimension: 'lifecycle',
      importance: 'key',
      category: 'event',
      domain: 'native-rtc',
      event: 'localOfferReady',
      sessionId,
      payload: {
        engine: 'native',
        layer: 'static',
        backend: 'libwebrtc',
        autoSignal: true,
        viewport: [2560, 1440],
        decoderAckMode: 'onDecode',
        microphoneEnabled: false,
        videoJitterMinDelayMs: null,
        audioJitterMinDelayMs: null,
        hasFieldTrials: false,
        iceServerCount: 2,
        preventResolutionDrops: true,
        maxVideoBitrateKbps: 15000,
      },
    })

    // 2. 动态层：30 分钟 1Hz 六维健康增量快照 + 偶发恢复决策
    for (let second = 1; second <= 1800; second++) {
      nativeRows.push({
        schemaVersion: 3,
        seq: nativeRows.length + 1,
        traceRunId: '1794116093651-native',
        tsMs: baseTs + second * 1000,
        traceProfile: 'production',
        dimension: 'media_supply',
        importance: 'key',
        category: 'state',
        domain: 'native-rtc',
        event: 'healthSnapshot',
        sessionId,
        payload: {
          engine: 'native',
          layer: 'dynamic',
          connectionState: 'connected',
          ownerState: 'stable-serving',
          faultDomain: 'none',
          issueChain: 'steady:healthy',
          videoHealth: 'healthy',
          presentationHealth: 'healthy',
          networkPressure: 'low',
          displayStable: true,
          cleanAnchorCommitted: true,
          inboundFpsAvg: 59.9,
          decodeFpsAvg: 59.8,
          presentFpsAvg: 59.7,
          lossAvg: 0.001,
          framesReceived: second * 60,
          framesDecoded: second * 60,
          framesForwarded: second * 60,
          framesPresented: second * 60,
          packetsLost: 2,
          videoPliCount: 1,
          videoNackCount: 12,
          rttMs: 18.4,
          jitterMs: 2.1,
          presentTailP95Ms: 7.8,
          prepareCostP95Ms: 1.6,
          srBackend: 'metalfx',
          fgEnabled: true,
          fgMode: 'balanced',
          displayRefreshHz: 120,
          sourceFpsEstimate: 60,
          fgWorkHeight: 720,
          fgDegradeLevel: 0,
          fgOriginalPresentedCount: second * 60,
          fgGeneratedPresentedCount: second * 60,
          fgGeneratedFailedCount: 0,
          fgGpuMs: 2.1,
          recordingActive: false,
          localAudioTrackBound: false,
          recoveryActions: 1,
          inputSent: second * 250,
          inputRefused: 0,
        },
      })
      if (second % 300 === 0) {
        nativeRows.push({
          schemaVersion: 3,
          seq: nativeRows.length + 1,
          traceRunId: '1794116093651-native',
          tsMs: baseTs + second * 1000 + 5,
          traceProfile: 'production',
          dimension: 'recovery',
          importance: 'key',
          category: 'decision',
          domain: 'native-rtc',
          event: 'supervisionAction',
          sessionId,
          payload: {
            engine: 'native',
            layer: 'dynamic',
            level: 'L1',
            action: 'requestKeyframe',
            reason: 'nack-burst',
            pliTriggered: true,
          },
        })
      }
    }

    nativeRows.push({
      schemaVersion: 3,
      seq: nativeRows.length + 1,
      traceRunId: '1794116093651-native',
      tsMs: baseTs + 1_801_000,
      traceProfile: 'production',
      dimension: 'lifecycle',
      importance: 'key',
      category: 'event',
      domain: 'native-rtc',
      event: 'sessionClosed',
      sessionId,
      payload: {
        engine: 'native',
        layer: 'lifecycle',
        videoFramesForwarded: 108000,
      },
    })

    let totalBytes = 0
    for (const row of nativeRows) {
      const bytes = encoder.encode(`${JSON.stringify(row)}
`).length
      expect(bytes, String(row.event)).toBeLessThanOrEqual(NATIVE_MAX_ROW_BYTES)
      totalBytes += bytes
    }
    const staticRows = nativeRows.filter(row => (row.payload as Record<string, unknown>).layer === 'static')
    const dynamicRows = nativeRows.filter(row => row.event === 'healthSnapshot')
    expect(staticRows).toHaveLength(1)
    expect(dynamicRows).toHaveLength(1800)
    expect(dynamicRows.every(row => !Object.hasOwn(row.payload as Record<string, unknown>, 'decoderAckMode'))).toBe(true)
    expect(totalBytes / 30).toBeLessThanOrEqual(327680)
  })
})
