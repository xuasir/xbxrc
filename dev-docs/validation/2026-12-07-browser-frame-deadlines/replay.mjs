// 原日志只读回放；新增时钟字段与逐帧输入明确标为机制模型。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'
import { gunzipSync } from 'node:zlib'

const root = process.cwd()
const out = path.join(root, 'dev-docs/validation/2026-12-07-browser-frame-deadlines')
const baseline = path.join(root, 'dev-docs/validation/2026-12-07-livetime-diagnosis')
const previous = JSON.parse(readFileSync(path.join(root, 'dev-docs/validation/2026-12-07-livetime-deep-diagnosis/offline-facts.json')))
const require = createRequire(path.join(root, 'package.json'))
const ts = require('typescript')
const cache = new Map()
const hashes = {}
let now = 1000
function load(file) {
  file = path.resolve(root, file)
  if (cache.has(file)) return cache.get(file)
  const source = readFileSync(file, 'utf8')
  hashes[path.relative(root, file)] = createHash('sha256').update(source).digest('hex')
  if (file.endsWith('.json')) return JSON.parse(source)
  const compiled = ts.transpileModule(source.replaceAll('import.meta.env.DEV', 'false'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, resolveJsonModule: true, esModuleInterop: true },
  }).outputText
  const module = { exports: {} }
  cache.set(file, module.exports)
  const localRequire = (spec) => {
    if (spec.startsWith('node:')) return require(spec)
    const resolved = path.resolve(path.dirname(file), spec)
    return load(existsSync(resolved) ? resolved : `${resolved}.ts`)
  }
  vm.runInNewContext(compiled, { module, exports: module.exports, require: localRequire, TextEncoder, setTimeout, clearTimeout, performance: { now: () => now, timeOrigin: 1796568173467 } }, { filename: file })
  return module.exports
}

const { FramePacer } = load('src/player/infra/render/frame-pacer.ts')
const { DecodedFrameObserver } = load('src/player/infra/render/decoded-frame-observer.ts')
const { BrowserRenderHealth, resolveBrowserRenderCause } = load('src/streaming/runtime/browser-render-health.ts')
const { resolveBrowserRenderDeadline } = load('src/streaming/runtime/browser-render-deadline.ts')
const { createBrowserRuntimeTrace } = load('src/streaming/runtime/browser-runtime-trace.ts')
const { projectProductionTracePayload } = load('src/shared/diagnostics/production-trace-contract.ts')
const contract = load('src/shared/diagnostics/production-trace-contract.json')

const histories = readdirSync(baseline).filter(id => /^\d+$/.test(id)).sort().map((id) => {
  const gzip = readFileSync(path.join(baseline, id, 'runtime-trace.jsonl.gz'))
  const sha256 = createHash('sha256').update(gzip).digest('hex')
  assert.equal(sha256, previous.bundles.find(window => window.id === id).archivedGzipSha256)
  return { id, sha256, rows: gunzipSync(gzip).toString('utf8').trim().split('\n').map(line => JSON.parse(line)) }
})
assert.equal(histories.reduce((sum, history) => sum + history.rows.length, 0), 1316)

const burst = new FramePacer()
const admitted = Array.from({ length: 12 }, (_, i) => 200 + i).filter(at => burst.admit(at)).length
assert.equal(admitted, 2)
assert.equal(burst.admit(230), true)
const ordinaryRates = {}
for (const fps of [53, 60, 90, 144, 165]) {
  const pacer = new FramePacer()
  ordinaryRates[fps] = Array.from({ length: fps * 10 }, (_, i) => i * 1000 / fps).filter(at => pacer.admit(at)).length
  assert.equal(ordinaryRates[fps], fps * 10)
}

const observer = new DecodedFrameObserver()
const combinedPacer = new FramePacer()
let submitted = 0
let burstDrops = 0
let closed = 0
const accept = (timestampUs, at) => {
  now = at
  observer.accept({ timestamp: timestampUs, duration: 16667, format: 'NV12', close: () => closed++ }, () => {
    if (combinedPacer.admit(now)) submitted++
    else burstDrops++
  })
}
for (let i = 0; i < 12; i++) accept(i * 16667, 1000 + i * 1000 / 60)
accept(12 * 16667, 1400)
assert.equal(submitted, 13) // 第一张停顿后帧即时承接。
for (let i = 13; i <= 25; i++) accept(i * 16667, 1400 + i - 12)
const catchup = observer.snapshot()
assert.ok(catchup.mediaAgeDropCount > 0)
assert.equal(closed, catchup.mediaAgeDropCount)
const submittedAfterCatchup = submitted
for (let i = 26; i < 86; i++) accept(i * 16667, 1413 + (i - 25) * 1000 / 60 + 150)
assert.equal(submitted - submittedAfterCatchup, 60)
assert.equal(observer.snapshot().mediaAgeDropCount, catchup.mediaAgeDropCount)
observer.dispose()

function stats(at, patch = {}) {
  return { statsObservationState: 'fresh', statsSampleId: `1:${at}`, statsSampledAtMs: at, rendererKind: 'webgl2', rendererFrameSource: 'main-thread', rendererTargetFps: 60,
    inboundVideoFps: 60, decodeFps: 60, callbackFps: 0, rendererSubmitFps: 0, rendererSubmitAgeMs: 200, rendererSubmitAgeObservedAtMs: at - 10,
    rendererExecution: { mode: 'window-read-worker-render', observedAtMs: at - 10, snapshotAgeMs: 10 }, rendererLatestVideoSequence: 100, rendererSubmittedVideoSequence: 100,
    browserStatsWindows: { short: { inboundFpsAvg: 60, decodeFpsAvg: 60, callbackFpsAvg: 60, rendererSubmitFpsAvg: 60, rendererCoverageMs: 3000, receivedCoverageMs: 3000, decodeCoverageMs: 3000 } }, ...patch }
}
const health = new BrowserRenderHealth()
assert.equal(resolveBrowserRenderCause(stats(4000)), 'frameDeliveryLimited')
const action = health.observe(stats(4000), 4000)
assert.equal(action.reason, 'rendererDeadlineExceeded')
assert.equal(action.fallback, false)
assert.equal(health.observe(stats(4250), 4250), undefined) // 15秒限频。
health.observe(stats(4500, { rendererSubmitAgeMs: 5 }), 4500)
assert.equal(health.warning, undefined)
assert.equal(resolveBrowserRenderCause(stats(4750, { rendererLatestVideoSequence: 101 })), 'renderStarvation')
assert.equal(resolveBrowserRenderDeadline(stats(5000, { rendererExecution: { mode: 'worker-direct', observedAtMs: 4000, snapshotAgeMs: 1000 } })), undefined)

const gpuModels = previous.bundles.flatMap(window => window.gpuFences.map(fence => {
  const result = resolveBrowserRenderDeadline(stats(fence.observedAtMs + 5, { rendererSubmitAgeMs: 5, rendererGpuTiming: { completion: { latest: fence } } }))
  return { id: window.id, seq: fence.seq, lowerBoundMs: fence.lowerBoundMs, upperBoundMs: fence.upperBoundMs, result: result?.cause ?? 'withinBudget' }
}))
assert.equal(gpuModels.length, 34)
assert.equal(gpuModels.filter(sample => sample.result === 'gpuCompletionLimited').length, 2)

async function throughProducer(event, payload) {
  let captured
  const trace = createBrowserRuntimeTrace({ context: () => ({ sessionId: '12345678-1234-1234-1234-123456789012', runtimeGeneration: 1, clientGeneration: 1 }), write: async params => { captured = params; return { accepted: true, disposition: 'enqueued' } } })
  trace.configure('production')
  assert.equal(trace.record(event, payload), true, `${event} failed admission`)
  assert.equal(await trace.flush(), true)
  assert.equal(trace.snapshot().producerRowOversized, 0)
  const writerRow = { schemaVersion: 3, seq: 500000, traceRunId: '1796570392490-8552-1', tsMs: 1796572335639, traceMode: 'production', traceProfile: 'production', domain: 'streaming-runtime-host', ...captured }
  const bytes = Buffer.byteLength(`${JSON.stringify(writerRow)}\n`)
  assert.ok(bytes <= contract.events.find(descriptor => descriptor.event === event).maxRowBytes)
  return { bytes, projection: captured.payload.projection ?? 'full', payload: captured.payload }
}

const supplyResults = []
for (const history of histories) {
  for (const row of history.rows.filter(row => row.event === 'decodedFrameSupplyObserved')) {
    const payload = structuredClone(row.payload)
    now = payload.observedAtMs
    // 用新增字段最完整的模型补证，历史设备实际值保持在原gzip。
    Object.assign(payload.decodedSupply, { frameTimestampUs: 1899682400, frameDurationUs: 16667, budgetQualification: { source: 'timestamp', samples: 8, qualified: true }, mediaAge: { state: 'relative', lowerBoundMs: 200.25, catchup: true, observedAtMs: now - 10 }, mediaAgeDrops: 1000 })
    const result = await throughProducer(row.event, payload)
    assert.equal(result.payload.decodedSupply.readWaitMaxMs, row.payload.decodedSupply.readWaitMaxMs)
    assert.equal(result.payload.decodedSupply.transferMaxMs, row.payload.decodedSupply.transferMaxMs)
    assert.equal(result.payload.decodedSupply.mediaAge.state, 'relative')
    supplyResults.push({ id: history.id, seq: row.seq, bytes: result.bytes, projection: result.projection })
  }
}
assert.equal(supplyResults.length, 90)

const capturedHealth = structuredClone(histories.flatMap(history => history.rows).find(row => row.event === 'browserPlaybackHealthObserved' && row.payload.audio?.state === 'ready').payload)
const distribution = { count: 256, retained: 256, p50Ms: 0.12456789, p95Ms: 1.12456789, p99Ms: 2.12456789, maxMs: 208.92456789, maxObservedMs: 254.12456789 }
capturedHealth.renderer.timing = Object.fromEntries(['duration', 'upload', 'submit', 'interval'].map(key => [key, distribution]))
capturedHealth.renderer.gpuTiming = { state: 'ready', queryCount: 108000, disjointCount: 0, duration: distribution, completion: { state: 'ready', completed: 3600, timeouts: 0, insertionCpuMaxMs: 0.2, latest: previous.bundles.flatMap(window => window.gpuFences).find(fence => fence.lowerBoundMs > 29) } }
Object.assign(capturedHealth.renderer, { submitAgeObservedAtMs: now - 10, snapshotAgeMs: 10 })
capturedHealth.frameSupply.totals = Object.fromEntries(contract.children.totals.map(key => [key, 123456]))
capturedHealth.frameSupply.delta.burstDrops = 10
capturedHealth.frameSupply.windows = Object.fromEntries(['short', 'long'].map(key => [key, Object.fromEntries(contract.children[key].map(field => [field, 60.12456789]))]))
const fullHealthBytes = Buffer.byteLength(JSON.stringify(projectProductionTracePayload('browserPlaybackHealthObserved', capturedHealth)))
assert.ok(fullHealthBytes > 3840)
const { compactProductionHealth } = load('src/shared/diagnostics/production-health-budget.ts')
const compactDiagnostic = compactProductionHealth(projectProductionTracePayload('browserPlaybackHealthObserved', capturedHealth))
writeFileSync(path.join(out, 'budget-diagnostic.json'), `${JSON.stringify({ bytes: Buffer.byteLength(JSON.stringify(compactDiagnostic)), sections: Object.fromEntries(Object.entries(compactDiagnostic).map(([key, value]) => [key, Buffer.byteLength(JSON.stringify(value))])) }, null, 2)}\n`)
const matureHealth = await throughProducer('browserPlaybackHealthObserved', capturedHealth)
assert.equal(matureHealth.projection, 'compact')
for (const section of ['network', 'recovery', 'frameSupply', 'renderer', 'audio', 'coverage', 'trace']) assert.ok(matureHealth.payload[section], `${section} retained`)
assert.equal(matureHealth.payload.frameSupply.delta.burstDrops, 10)
assert.equal(matureHealth.payload.trace.producerRowOversized, capturedHealth.trace.producerRowOversized)

const historicalMedia = histories.flatMap(history => history.rows).filter(row => row.event === 'browserPlaybackAnomalySample' && row.payload.sampledAtMs !== undefined)
assert.equal(historicalMedia.length, 287)
assert.equal(historicalMedia.filter(row => row.payload.submitAgeObservedAtMs !== undefined).length, 0)
const result = {
  status: 'PASS', qualification: 'historical bytes through actual producer; per-frame timing and added clocks are explicit mechanism models; physical playback remains pending',
  originals: histories.map(({ id, sha256, rows }) => ({ id, archivedGzipSha256: sha256, rows: rows.length })),
  cases: { burst: { candidates: 12, oldAdmitted: 12, admitted, resumedImmediately: true, ordinaryRates }, mediaCatchup: { supplied: 26, submitted: submittedAfterCatchup, mediaStaleDrops: catchup.mediaAgeDropCount, burstDrops, ordinaryLateFramesAccepted: 60, qualification: 'relative delay released only during qualified catchup' }, deadline: { ageMs: 200, averageFps: 60, oldCause: 'renderStable', cause: 'frameDeliveryLimited', actionReason: action.reason, fallback: action.fallback, recovered: true, staleWorkerQualified: false }, gpu: { uniqueSamples: gpuModels.length, thresholdCrossings: 2, samples: gpuModels, qualification: 'completed historical fences evaluated with fresh synthetic stats clocks; alert counterfactual' }, production: { historicalSupplyRecords: supplyResults.length, maxSupplyWriterRowBytes: Math.max(...supplyResults.map(item => item.bytes)), compactSupplyRecords: supplyResults.filter(item => item.projection === 'compact').length, supplyRows: supplyResults, fullMatureHealthPayloadBytes: fullHealthBytes, compactMatureHealthWriterRowBytes: matureHealth.bytes, sectionsRetained: ['network', 'recovery', 'frameSupply', 'renderer', 'audio', 'coverage', 'trace'] }, historicalQualification: { mediaSamples: historicalMedia.length, exactSubmitAgeClocks: 0, deviceDeadlineRetroactiveVerdict: 'INSUFFICIENT_EVIDENCE' } },
  sourceSha256: hashes,
}
writeFileSync(path.join(out, 'replay.json'), `${JSON.stringify(result, null, 2)}\n`)
console.log(JSON.stringify({ status: result.status, cases: Object.keys(result.cases), supplyRecords: supplyResults.length, maxSupplyBytes: result.cases.production.maxSupplyWriterRowBytes, compactHealthBytes: matureHealth.bytes }))
