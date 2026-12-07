import { describe, expect, it } from 'vitest'
import { BrowserReceiveArrivalProjection } from '../../player/app/stats/browser-arrival'
import { facts, observation } from './__fixtures__/playback'
import { createBrowserPlaybackTrace } from './browser-playback-trace'
import { PlaybackHealthWindow } from './playback-health'

function payload(window: PlaybackHealthWindow, at = 1000) {
  return window.payload(at, facts, 1, {}) as any
}

describe('production playback buckets', () => {
  it('retains a receive hole after the final sample recovers and keeps source coverage qualified', () => {
    const window = new PlaybackHealthWindow()
    const projection = new BrowserReceiveArrivalProjection()
    for (const at of [0, 250, 500, 750, 1000]) {
      const receiving = at === 1000 ? 100 : 0
      const current = observation(at, {}, {
        inboundVideo: { id: 'video', packetsReceived: receiving, lastPacketReceivedTimestamp: performance.timeOrigin },
        inboundAudio: { id: 'audio', packetsReceived: receiving, lastPacketReceivedTimestamp: performance.timeOrigin },
        transport: { id: 'transport', selectedCandidatePairId: 'pair', packetsReceived: receiving, bytesReceived: receiving * 100, bytesSent: at },
        selectedCandidatePair: { id: 'pair', lastPacketReceivedTimestamp: performance.timeOrigin },
      })
      current.sample.receiveArrival = projection.observe(current.sample)
      window.observe(current)
    }
    expect(payload(window).network.receiveArrival).toMatchObject({ state: 'transport-idle', coverageMs: 1000, videoPacketsDelta: 100, audioPacketsDelta: 100, inboundPacketsDelta: 100, inboundBytesDelta: 10000, outboundBytesDelta: 1000, maxVideoIdleMs: 750, maxAudioIdleMs: 750, maxInboundIdleMs: 750, maxPairPacketAgeMs: 1000 })
    window.advance(1000)
    const next = observation(1250)
    next.sample.receiveArrival = { state: 'unknown', resetReason: 'generationReset' }
    window.observe(next)
    expect(payload(window, 1250).network.receiveArrival).toMatchObject({ state: 'unknown', coverageMs: 0, resetReasons: ['generationReset'] })
    expect(payload(window, 1250).network.receiveArrival.maxVideoIdleMs).toBeUndefined()
  })

  it('automatically captures arrival gaps and emits the first import once per context with retry', () => {
    let at = 0
    let failHealth = true
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => facts, trace: () => ({}), write: (event, payload) => {
      if (event === 'rendererFirstUploadObserved' && failHealth)
        return false
      rows.push({ event, payload })
      return true
    } })
    trace.begin()
    for (at = 0; at <= 3000; at += 250) {
      failHealth = at < 1250
      trace.observe(observation(at, { rendererFirstUpload: { contextEpoch: at < 2500 ? 1 : 2, state: 'completed', texImageMs: 200, errorCheckMs: 206 } }, { receiveArrival: { state: at === 500 ? 'transport-idle' : 'receiving', elapsedMs: 250, videoIdleMs: at === 500 ? 250 : 0, inboundIdleMs: at === 500 ? 250 : 0 } }))
    }
    trace.end()
    expect(rows.filter(row => row.event === 'rendererFirstUploadObserved')).toHaveLength(2)
    expect(rows.find(row => row.event === 'browserPlaybackAnomalyObserved')?.payload.reason).toBe('arrivalGap')
    expect(rows.find(row => row.event === 'browserPlaybackAnomalySample' && row.payload.receiveArrival?.state === 'transport-idle')).toBeDefined()
    expect(trace.snapshot().anomalyBytes).toBeLessThanOrEqual(131072)
  })

  it('publishes capability manifests for source clocks and content changes while numeric FPS noise stays local', () => {
    let fps = 60
    let clock = 'rtpTimestamp'
    let expected = 60
    const rows: Array<Record<string, unknown>> = []
    const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => 0, facts: () => ({ ...facts, configuration: { ...facts.configuration, expectedFps: expected }, capabilities: { ...facts.capabilities, sourceCadenceState: 'known', observedSourceFps: fps, sourceFpsClock: clock } }), trace: () => ({}), write: (event, row) => {
      if (event === 'playbackObservationManifest')
        rows.push(row)
      return true
    } })
    trace.begin()
    for (const value of [60.00001, 59.9999, 61, 104]) {
      fps = value
      trace.manifest('capabilityChanged')
    }
    expect(rows).toHaveLength(1)
    clock = 'mediaTime'
    trace.manifest('capabilityChanged')
    expect(rows).toHaveLength(2)
    expected = fps = 30
    trace.manifest('capabilityChanged')
    expect(rows).toHaveLength(3)
    expect(rows[2]).toMatchObject({ configuration: { expectedFps: 30 }, capabilities: { observedSourceFps: 30 } })
    trace.end()
  })

  it('keeps decoded read/drop deltas within one reader generation', () => {
    const window = new PlaybackHealthWindow()
    const sample = (at: number, reader: number, read: number) => observation(at, {
      rendererExecution: { mode: 'worker-direct', state: 'ready', scope: { surfaceGeneration: 1, videoGeneration: 1, readerGeneration: reader, linkEpoch: reader }, link: { frames: read, acknowledgements: read, rejectedFrames: 0, heldFrames: 1, frameQueueLimit: 1, applicationFrameLimit: 3, messagesReceived: read, messagesSent: read, bytesReceived: 0, bytesSent: 0, readFrames: read, deliveredFrames: read - 1, overwrittenFrames: 1, staleDrops: 0 } },
    })
    window.observe(sample(0, 1, 10))
    window.observe(sample(250, 1, 25))
    window.observe(sample(500, 2, 1))
    window.observe(sample(750, 2, 16))
    window.observe(sample(1000, 2, 31))
    expect(payload(window).frameSupply.delta).toMatchObject({ read: 45, delivered: 45, readerOverwrites: 0, staleDrops: 0 })
  })
  it('covers every 250ms interval, including a short deficit and a callback spike', () => {
    const window = new PlaybackHealthWindow()
    window.observe(observation(0))
    window.observe(observation(250, { maxCallbackIntervalMs: 135, maxPresentedFramesDelta: 8, rendererSubmittedFramesTotal: 0 }))
    window.observe(observation(500, { rendererSubmittedFramesTotal: 15 }))
    window.observe(observation(750, { rendererSubmittedFramesTotal: 30 }))
    window.observe(observation(1000, { rendererSubmittedFramesTotal: 45 }))
    const row = payload(window)
    expect(row.frameSupply).toMatchObject({ receivedFps: 60, rendererSubmitFps: 45, maxCallbackIntervalMs: 135, maxPresentedFramesDelta: 8, delta: { received: 60, rendererSubmit: 45 } })
    expect(row.coverage).toMatchObject({ validMs: 1000, ratio: 1 })
    window.advance(1000)
    for (const at of [1250, 1500, 1750, 2000]) window.observe(observation(at, { rendererSubmittedFramesTotal: at * 0.06 - 15 }))
    expect(payload(window, 2000).frameSupply).toMatchObject({ receivedFps: 60, rendererSubmitFps: 60, maxCallbackIntervalMs: 0 })
  })

  it('preserves measured zero and marks unmatched or missing counters unavailable', () => {
    const window = new PlaybackHealthWindow()
    for (const at of [0, 250, 500, 750, 1000]) window.observe(observation(at, { rendererSubmittedFramesTotal: 0, videoPresentFramesTotal: undefined }))
    expect(payload(window).frameSupply).toMatchObject({ rendererSubmitFps: 0, videoPresentFps: undefined })
    const missing = new PlaybackHealthWindow()
    missing.observe(observation(0))
    missing.observe(observation(1000, { statsSampleId: 'other' }))
    expect(payload(missing)).toMatchObject({ counterObservationState: 'unavailable', coverage: { validMs: 0 }, frameSupply: { receivedFps: undefined } })
  })

  it('segments generation changes, counter resets and repeated sample IDs', () => {
    const window = new PlaybackHealthWindow()
    window.observe(observation(0))
    window.observe(observation(250))
    window.observe(observation(250))
    window.observe(observation(500, { rendererGeneration: 2, rendererSubmittedFramesTotal: 0 }))
    window.observe(observation(750, { rendererGeneration: 2, rendererSubmittedFramesTotal: 10 }))
    window.observe(observation(1000, { rendererGeneration: 2, rendererSubmittedFramesTotal: 20 }))
    expect(payload(window)).toMatchObject({ window: { sampleCount: 5, partial: true, resetReasons: ['generationReset', 'counterReset'] }, frameSupply: { delta: { rendererSubmit: 35 } }, coverage: { counterMs: { rendererSubmit: 750 } } })
  })

  it('keeps sampling pending evidence and finite late-response coverage', () => {
    const window = new PlaybackHealthWindow()
    window.observe(observation(0))
    window.observe(observation(250))
    const heartbeat = window.payload(2000, facts, 1, {}, true, { pending: true, startedAtMs: 300 }) as any
    expect(heartbeat).toMatchObject({ collection: { state: 'pending', ageMs: 1700 }, observationState: 'stale', window: { endMs: 2000 }, coverage: { validMs: 250, ratio: 0.125, maxSampleGapMs: 1750 } })
    window.advance(2000)
    window.observe(observation(2250))
    window.observe(observation(2500))
    expect(payload(window, 2500).coverage.ratio).toBe(0.5)
  })
})

describe('production playback lifecycle and hard budgets', () => {
  it('compares local delivery to observed supply while retaining known source and freeze alarms', () => {
    for (const [source, submitted, expected] of [['unknown', 30, false], ['unknown', 20, true], ['known', 30, true]] as const) {
      let at = 0
      const reasons: string[] = []
      const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => ({ ...facts, capabilities: { ...facts.capabilities, sourceCadenceState: source } }), trace: () => ({}), write: (event, row) => {
        if (event === 'browserPlaybackAnomalyObserved')
          reasons.push(String(row.reason))
        return true
      } })
      trace.begin()
      trace.observe(observation(0))
      at = 3000
      trace.observe(observation(at, { browserStatsWindows: { short: { durationMs: 3000, receivedCoverageMs: 3000, rendererCoverageMs: 3000, inboundFpsAvg: 30, rendererSubmitFpsAvg: submitted } } }))
      expect(reasons.includes('supplyDeficit')).toBe(expected)
      at = 3250
      trace.observe(observation(at, {}, { inboundVideo: { id: 'rtp', freezeCount: 1 } }))
      expect(reasons).toContain('freeze')
      trace.end()
    }
  })

  it('publishes a late fresh heartbeat while a new sample completes without a sampling alarm', () => {
    let at = 0
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => facts, trace: () => ({}), write: (event, payload) => {
      rows.push({ event, payload })
      return true
    } })
    trace.begin()
    for (const time of [0, 250, 500, 750, 999]) {
      at = time
      trace.observe(observation(at))
    }
    at = 1250
    trace.collectionState({ pending: true, startedAtMs: at })
    expect(rows.find(row => row.event === 'browserPlaybackHealthObserved')?.payload).toMatchObject({ sampleAgeMs: 251, observationState: 'fresh', collection: { state: 'pending', ageMs: 0 }, coverage: { ratio: 1 } })
    at = 1251
    trace.observe(observation(at))
    trace.collectionState({ pending: false, startedAtMs: 1250 })
    expect(rows.some(row => row.event === 'browserPlaybackAnomalyObserved' && row.payload.reason === 'samplingUnavailable')).toBe(false)
    trace.end()
  })

  it('reports a sample gap when collection remains pending beyond freshness', () => {
    let at = 0
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({ enabled: () => true, now: () => at, facts: () => facts, trace: () => ({}), write: (event, payload) => {
      rows.push({ event, payload })
      return true
    } })
    trace.begin()
    trace.observe(observation(0))
    at = 250
    trace.collectionState({ pending: true, startedAtMs: at })
    at = 1251
    trace.tick()
    expect(rows.find(row => row.event === 'browserPlaybackHealthObserved')?.payload).toMatchObject({ sampleAgeMs: 1251, observationState: 'stale', collection: { state: 'pending', ageMs: 1001 } })
    expect(rows.some(row => row.event === 'browserPlaybackAnomalyObserved' && row.payload.reason === 'samplingUnavailable')).toBe(true)
    trace.end()
  })

  it('closes a previous observation epoch on begin and retains a heartbeat-derived gap in the ending summary', () => {
    let at = 0
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({
      enabled: () => true,
      now: () => at,
      facts: () => facts,
      trace: () => ({
      }),
      write: (event, payload) => {
        rows.push({
          event,
          payload,
        })
        return true
      },
    })
    trace.begin()
    trace.observe(observation(0))
    at = 250
    trace.observe(observation(at))
    at = 4000
    trace.tick()
    trace.begin()
    const summary = rows.find(row => row.event === 'playbackSessionSummary')!
    expect(summary.payload).toMatchObject({ ended: true, reason: 'superseded', observationEpoch: 1, coverage: { maxSampleGapMs: 3750 } })
    expect(rows.at(-1)?.payload).toMatchObject({ observationEpoch: 2, reason: 'initial' })
    trace.end()
  })
  it('keeps 30min continuous health, checkpoints and a bounded anomaly ring', () => {
    let at = 0
    let enabled = true
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({
      enabled: () => enabled,
      now: () => at,
      facts: () => facts,
      trace: () => ({
      }),
      write: (event, payload) => {
        rows.push({
          event,
          payload,
        })
        return true
      },
    })
    trace.begin()
    for (at = 0; at <= 1800000; at += 250) {
      trace.observe(observation(at))
      trace.tick()
    }
    trace.end()
    const health = rows.filter(row => row.event === 'browserPlaybackHealthObserved')
    expect(health.length).toBeGreaterThanOrEqual(1800)
    expect(health.length).toBeLessThanOrEqual(1801)
    expect(health.every(row => JSON.stringify(row).length + 384 <= 4096)).toBe(true)
    const summary = rows.filter(row => row.event === 'playbackSessionSummary')
    expect(summary.length).toBe(61)
    expect(summary.at(-1)?.payload).toMatchObject({ ended: true, totals: { received: 108000, rendererSubmit: 108000 }, coverage: { validMs: 1800000 } })
    expect(rows.reduce((sum, row) => sum + JSON.stringify(row).length + 384, 0) / 30).toBeLessThan(327680)
    expect(trace.snapshot().ringSamples).toBe(0)
    enabled = false
    trace.begin()
    trace.observe(observation(1800250))
    trace.end()
    expect(rows.length).toBe(health.length + summary.length + 2)
  })

  it('captures pre/post windows and tracks sustained symptoms through detail cooldown', () => {
    let at = 0
    const rows: Array<{ event: string, payload: any }> = []
    const trace = createBrowserPlaybackTrace({
      enabled: () => true,
      now: () => at,
      facts: () => facts,
      trace: () => ({
      }),
      write: (event, payload) => {
        rows.push({
          event,
          payload,
        })
        return true
      },
    })
    trace.begin()
    for (at = 0; at <= 125000; at += 250) {
      trace.observe(observation(at, { maxCallbackIntervalMs: at >= 5000 ? 150 : 16 }))
      trace.tick()
      expect(trace.snapshot().ringSamples).toBeLessThanOrEqual(60)
      expect(trace.snapshot().anomalyBytes).toBeLessThanOrEqual(131072)
    }
    trace.end('quit')
    const samples = rows.filter(row => row.event === 'browserPlaybackAnomalySample')
    const before = samples.filter(row => row.payload.phase === 'before')
    expect(before.length).toBeGreaterThan(0)
    expect(samples.every(row => JSON.stringify(row).length + 384 <= 2048)).toBe(true)
    const states = rows.filter(row => row.event === 'browserPlaybackAnomalyObserved')
    expect(states.filter(row => row.payload.phase === 'windowStart')).toHaveLength(3)
    expect(states.filter(row => row.payload.phase === 'start')).toHaveLength(1)
    expect(rows.at(-1)?.payload.anomalies.durationMs).toBeGreaterThanOrEqual(120000)
    expect(states.find(row => row.payload.phase === 'windowEnd')?.payload.coverage).toMatchObject({ beforeMs: 5000, afterMs: 10000, partial: false })
  })
})
