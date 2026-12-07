// 使用实际InputCore/RenderWorkerHost源码；时钟、消息和RPC端点属于离线模型。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'
import { performance as cpu } from 'node:perf_hooks'

const root = process.cwd()
const out = path.join(root, 'dev-docs/validation/2026-12-07-livetime-feedback-main-cost')
const require = createRequire(path.join(root, 'package.json'))
const ts = require('typescript')
const hashes = {}
let now = 0
let nextTimer = 0
const timers = new Map()
const setTimer = (fn, delay, repeat = false) => {
  const id = ++nextTimer
  timers.set(id, { fn, at: now + delay, repeat, delay })
  return id
}
function runTimer(lateness = 0) {
  const [id, timer] = [...timers].sort((a,b) => a[1].at - b[1].at)[0]
  now = timer.at + lateness
  timers.delete(id)
  if (timer.repeat) timers.set(id, { ...timer, at: now + timer.delay })
  timer.fn()
}
const origin = 1796568172634.6
const stubs = {
  'src/player/infra/render/render-direct-reader.ts': {},
  'src/player/infra/render/render-surface-observation.ts': { observeRenderSurface: () => ({}) },
  'src/player/infra/render/video-frame-source.ts': { getVideoFrameSource: () => ({ videoGeneration: 1 }) },
  'src/player/infra/render/webgl-main-surface.ts': {},
  'src/services/rpc.ts': { rpc: { runtimeTrace: { recordBatch: async ({ records }) => ({ results: records.map(() => ({ accepted: true, disposition: 'enqueued' })) }) } } },
}
function loader(before = false) {
  const cache = new Map()
  return function load(file) {
    file = path.resolve(root, file)
    const relative = path.relative(root, file)
    if (stubs[relative]) return stubs[relative]
    if (cache.has(file)) return cache.get(file)
    let source = readFileSync(file, 'utf8')
    hashes[relative] = createHash('sha256').update(source).digest('hex')
    if (file.endsWith('.json')) return JSON.parse(source)
    if (before && relative.endsWith('/InputCore.ts')) {
      assert.ok(source.includes('FEEDBACK_BATCH_MS - oldestAge'))
      assert.ok(source.includes('(!this.feedbackBlocked && oldestAge >= FEEDBACK_BATCH_MS)'))
      source = source.replace('Math.max(0, FEEDBACK_BATCH_MS - oldestAge)', 'Math.max(0, Math.min(FEEDBACK_BATCH_MS, FEEDBACK_SEND_BUDGET_MS - oldestAge))')
        .replace('this.frameMetadataQueue.length > 30 || (!this.feedbackBlocked && oldestAge >= FEEDBACK_BATCH_MS)', 'this.frameMetadataQueue.length > 30')
    }
    const compiled = ts.transpileModule(source.replaceAll('import.meta.env.DEV', 'false').replaceAll('import.meta.url', '"file:///model.ts"'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
    }).outputText
    const module = { exports: {} }
    cache.set(file, module.exports)
    const localRequire = spec => {
      const resolved = spec.startsWith('@shared/') ? path.join(root, 'src/shared', spec.slice(8)) : path.resolve(path.dirname(file), spec)
      return load(existsSync(resolved) ? resolved : `${resolved}.ts`)
    }
    vm.runInNewContext(compiled, { module, exports: module.exports, require: localRequire, TextEncoder, URL,
      setTimeout: (fn,d) => setTimer(fn,d), clearTimeout: id => timers.delete(id),
      setInterval: (fn,d) => setTimer(fn,d,true), clearInterval: id => timers.delete(id),
      performance: { now: () => now, timeOrigin: origin },
    }, { filename: file })
    return module.exports
  }
}

const load = loader()
const beforeLoad = loader(true)
const current = load('src/player/app/input/InputCore.ts').InputCore
const before = beforeLoad('src/player/app/input/InputCore.ts').InputCore
function feedbackCase(Core, deliveryAge, lateness) {
  now = 20
  timers.clear()
  const frames = []
  const core = new Core({ isStreamOwner: () => true, currentState: () => undefined, trace: () => {}, packet: p => { if (p.metadataFrames) frames.push({ at: now, count: p.metadataFrames }) }, processedFrame: () => {} })
  core.start({ send: () => true, getReadyState: () => 'open', bufferedAmount: () => 0 })
  core.addProcessedFrame({ serverDataKey: 1, firstFramePacketArrivalTimeMs: 1, frameSubmittedTimeMs: 2, frameDecodedTimeMs: 3, frameRenderedTimeMs: 4 }, now - deliveryAge)
  const immediate = frames.length > 0
  if (!immediate) runTimer(lateness)
  const result = { deliveryAgeMs: deliveryAge, timerLatenessMs: lateness, immediate, actualSendAgeMs: core.snapshotFeedback().sendAge.maxObservedMs, misses: core.snapshotFeedback().deadlineMisses }
  core.stop()
  assert.equal(timers.size, 0)
  return result
}
const feedback = [[0,0],[7,0],[7,2],[15,2],[18,0]].map(([age,late]) => ({ before: feedbackCase(before,age,late), after: feedbackCase(current,age,late) }))
assert.deepEqual(feedback.map(c => c.after.actualSendAgeMs), [8,8,10,15,18])
assert.deepEqual(feedback.map(c => c.before.actualSendAgeMs), [8,15,17,18,18])
assert.equal(feedback[4].after.misses, 1) // 已到达时超期的事实继续计数。

const { RenderWorkerHost } = load('src/player/infra/render/render-worker-host.ts')
const { RenderObservation } = load('src/player/infra/render/render-observation.ts')
const { recordStreamTrace, configureRuntimeTraceTransport, runtimeTraceTransport } = load('src/services/runtime-trace.ts')
configureRuntimeTraceTransport({ profile: 'production' })
const observations = new RenderObservation()
for (let i=0; i<300; i++) {
  now = 1000 + i * 1000/60
  observations.record({ localSequence: i+1, receivedAtMs: now-1, readFinishedAtEpochMs: origin+now-2, clockUncertaintyMs: 2 }, false, 0.4, 0.3, 0.1, now-0.4)
}
const summary = { count: 256, retained: 256, capacity: 256, meanMs: 0.123456789, p50Ms: 0.1, p95Ms: 1.123456789, p99Ms: 2.123456789, maxMs: 208.9123456789, maxObservedMs: 254.123456789 }
const supply = { readFrames: 110375, sentFrames: 110305, receivedFrames: 110305, latestOverwriteCount: 70, staleFrameDropCount: 0, lastSequence: 110375, pixelFormat: 'NV12', workerRead: 110375, workerDelivered: 110305, workerAcked: 110305, ack: 110305, supplyClock: { offsetMs: -0.1, state: 'calibrated', uncertaintyMs: 2.6 },
  readWait: summary, receiveInterval: summary, transfer: summary, consume: summary, pendingWait: summary, ackRoundTrip: summary, ackDelivery: summary,
  mediaAge: { state: 'relative', lowerBoundMs: 1.25, catchup: false, observedAtMs: now }, mediaAgeDropCount: 0,
}
const host = new RenderWorkerHost({}, { targetFps: 60 })
const workerCalls = []
host.worker = { postMessage: command => workerCalls.push(command) }
host.state = 'ready'
host.mode = 'window-read-worker-render'
host.canvas = { isConnected: true }
const p = host.clock.probe(origin + now)
host.clock.accept({ ...p, receivedAtEpochMs: origin + now, sentAtEpochMs: origin + now }, origin + now)
const common = { gpuObjects: 2, frameRequests: 1, animationCallbacks: 0, captureWaiters: 0, domNodes: 0, outputWidth: 2560, outputHeight: 1440,
  decodedFramesReceived: 110305, renderFrameSource: 'main-thread', superResolutionActive: false, videoUploadMethod: 'texImage2D', videoTextureFullUploads: 110305, videoTextureSubUploads: 0, videoTextureReuseCount: 0, decodedFrameSupply: supply,
}
function message(aggregate) {
  const resources = { ...(aggregate ? observations.snapshot() : observations.snapshotCounters()), ...common }
  if (aggregate) resources.gpuTiming = { state: 'ready', queryCount: 100, duration: summary, completion: { state: 'ready', completed: 100, timeouts: 0, latest: { submittedAtMs: now, observedAtMs: now+1, lowerBoundMs: 0, upperBoundMs: 1, frameSequence: 300 } } }
  return { type: 'snapshot', snapshot: { scope: host.scope, renderEpoch: 1, observedAtEpochMs: origin+now, timeOriginMs: origin, sourceWidth: 2560, sourceHeight: 1440, latestSequence: 110375, resources,
    context: { contextLost: false, contextAttributes: { alpha: false, antialias: false, depth: false, desynchronized: true, failIfMajorPerformanceCaveat: false, powerPreference: 'high-performance', premultipliedAlpha: false, preserveDrawingBuffer: false, stencil: false } },
    link: { frames: 110305, acknowledgements: 110305, rejectedFrames: 0, heldFrames: 1, frameQueueLimit: 1, applicationFrameLimit: 3, messagesReceived: 110679, messagesSent: 110679, bytesReceived: 107258678, bytesSent: 58062132, readFrames: 110375, deliveredFrames: 110305, overwrittenFrames: 70, staleDrops: 0 },
    observation: { snapshots: 18063, aggregateCount: 1807, cpuTotalMs: 3331.8000000028987, cpuMaxMs: 3.5 } } }
}
const messages = Array.from({length: 10}, (_,i) => message(i===0))
const jsonSizes = messages.map(m => JSON.stringify(m).length * 2)
let sink
function measure(fn, iterations=10000) {
  for(let i=0;i<1000;i++) sink=fn(i)
  const times=[]
  for(let i=0;i<iterations;i++) { const start=cpu.now(); sink=fn(i); times.push(cpu.now()-start) }
  times.sort((a,b)=>a-b)
  return { iterations, meanMs: times.reduce((a,b)=>a+b,0)/times.length, p95Ms: times[Math.ceil(times.length*0.95)-1], p99Ms: times[Math.ceil(times.length*0.99)-1], maxMs: times.at(-1) }
}
// 同步structuredClone仅作Node复制代理；浏览器postMessage的端到端等待另行取证。
const cloning = measure(i => structuredClone(messages[i%10]))
const bytesBefore=host.controlBytesReceived
host.nextExecutionTraceAtMs=Infinity
const receive = measure(i => { host.onMessage(messages[i%10]); workerCalls.length=0; return host.latest })
assert.equal(host.controlBytesReceived-bytesBefore, jsonSizes.reduce((a,b)=>a+b,0)*1100)
const consumption = measure(() => host.snapshotResources())
const projection = measure(i => JSON.parse(JSON.stringify({ event: 'renderExecutionObserved', payload: { gpuObjects: 2, frameRequests: 1, execution: host.snapshotResources().execution } })))
const traceTimes=[]
for(let i=0;i<1100;i++) {
  const payload=host.snapshotResources()
  const start=cpu.now()
  const pending=recordStreamTrace('execution', { event: 'renderExecutionObserved', payload })
  const elapsed=cpu.now()-start
  await pending
  if(i>=100) traceTimes.push(elapsed)
}
assert.equal(await runtimeTraceTransport.flush(),true)
assert.equal(timers.size,0)
traceTimes.sort((a,b)=>a-b)
const trace = { iterations: traceTimes.length, meanMs: traceTimes.reduce((a,b)=>a+b,0)/traceTimes.length, p95Ms: traceTimes[Math.ceil(traceTimes.length*0.95)-1], p99Ms: traceTimes[Math.ceil(traceTimes.length*0.99)-1], maxMs: traceTimes.at(-1) }
const result = { status: 'PASS', qualification: 'actual source with modeled timing and render payloads; Node/V8 microbench, RPC stub, no device IPC/GC attribution',
  feedback, mainCost: { jsonUtf16BytesPerSecondAt10Hz: jsonSizes.reduce((a,b)=>a+b,0), messages: jsonSizes, cloning, receive, consumption, jsonCaptureProxy: projection, recordStreamTraceWithStubRpc: trace,
    approximateMeasuredSynchronousMsPerSecondAt10HzAnd4HzAnd1Hz: receive.meanMs*10 + consumption.meanMs*4 + trace.meanMs }, sourceSha256: hashes,
  temporaryPathsCreated: [], validationRepairs: ['timeline: inputEpoch may advance through source barriers while channel and feedback counters remain continuous; record epoch boundaries and verify monotonic counters'],
}
writeFileSync(path.join(out,'replay.json'), `${JSON.stringify(result,null,2)}\n`)
console.log(JSON.stringify({ status: result.status, feedback, mainCost: result.mainCost }))
