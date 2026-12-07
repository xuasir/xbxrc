// 实际Main/Render诊断源码的固定缓存成本模型；时钟与端点由Node受控。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'
import { performance as cpu } from 'node:perf_hooks'

const root = process.cwd()
const out = path.join(root, 'dev-docs/validation/2026-12-07-livetime-main-peak-evidence')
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
const { RenderWorkerHost } = load('src/player/infra/render/render-worker-host.ts')
const { FrameSupplyDiagnostics } = load('src/player/infra/render/frame-supply-diagnostics.ts')
const { projectProductionTracePayload } = load('src/shared/diagnostics/production-trace-contract.ts')
const host = new RenderWorkerHost({}, { targetFps: 60 })
host.worker = { postMessage: () => {} }
host.state = 'ready'
host.mode = 'window-read-worker-render'
host.canvas = { isConnected: true }
host.nextExecutionTraceAtMs = Infinity
now = 5500
const probe = host.clock.probe(origin + now)
host.clock.accept({ ...probe, receivedAtEpochMs: origin + now, sentAtEpochMs: origin + now }, origin + now)
const diagnostics = new FrameSupplyDiagnostics()
for (let i=0;i<4;i++) {
  const at = 1000+i*1000
  for (const [j,severity] of [[0,35],[1,200]]) diagnostics.record({ sequence:i*2+j+1, atMs:at+j*200, startup:false, reasons:['readWait','receiveGap'], severityMs:severity, times:[origin+at-severity,origin+at,origin+at,origin+at+1,origin+at+2,origin+at+3,origin+at+4],offsetMs:0,uncertaintyMs:2 })
}
const diagnostic = diagnostics.snapshot(now)
assert.equal(diagnostic.samples.length,4)
assert.equal(diagnostic.peaks.length,4)
assert.equal(JSON.stringify(diagnostic.peaks.map(p=>p.severityMs)), '[200,200,200,200]')
const distribution = { count:256,retained:256,p50Ms:1,p95Ms:2,p99Ms:3,maxMs:254,maxObservedMs:254 }
const supply = { schemaVersion:1,readerGeneration:1,clockDomain:'performanceEpoch',observedAtMs:origin+now,receivedMessages:110305,deliveredFrames:110305,staleFrameDropCount:0,invalidClockCount:0,deliveryBudgetMs:50,workerReadFrames:110375,workerSentFrames:110305,workerOverwriteCount:70,workerAckCount:110305,clock:host.clock.snapshot(origin+now),diagnostics:diagnostic,timing:Object.fromEntries(['readWait','pendingWait','transfer','consume','receiveInterval','ackRoundTrip','ackDelivery'].map(k=>[k,distribution])) }
const messages = Array.from({length:10},(_,i)=>({type:'snapshot',snapshot:{scope:host.scope,renderEpoch:1,observedAtEpochMs:origin+now,timeOriginMs:origin,sourceWidth:2560,sourceHeight:1440,latestSequence:110305,resources:{gpuObjects:2,frameRequests:1,animationCallbacks:0,captureWaiters:0,domNodes:0,decodedFramesReceived:110305,...(i===0?{decodedFrameSupply:supply}:{} )},context:{contextLost:false},link:{frames:110305,acknowledgements:110305,heldFrames:1},observation:{snapshots:18000,aggregateCount:1800,cpuTotalMs:3300,cpuMaxMs:3.5}}}))
let sink
function measure(fn, iterations=10000) {
  for(let i=0;i<1000;i++) sink=fn(i)
  const values=[]
  for(let i=0;i<iterations;i++){const t=cpu.now();sink=fn(i);values.push(cpu.now()-t)}
  values.sort((a,b)=>a-b)
  return {iterations,meanMs:values.reduce((a,b)=>a+b,0)/values.length,p95Ms:values[Math.ceil(values.length*.95)-1],p99Ms:values[Math.ceil(values.length*.99)-1],maxMs:values.at(-1)}
}
const cloning = measure(i=>structuredClone(messages[i%10]))
const receive = measure(i=>host.onMessage(messages[i%10]))
assert.equal(host.mainDiagnostics.dispatches.length,64)
for(let i=0;i<16;i++)host.mainDiagnostics.tasks.push({atMs:origin+1000+i*200,durationMs:200})
const consumption = measure(()=>host.snapshotResources())
const resource = host.snapshotResources()
assert.equal(resource.decodedFrameSupply.diagnostics.peaks.length,4)
assert.ok(resource.decodedFrameSupply.diagnostics.peaks[0].mainThread)
const observation = measure(()=>diagnostics.snapshot(now))
const projected=projectProductionTracePayload('browserPlaybackAnomalySample',{phase:'frameSupply',decodedSupply:{diagnostics:{selection:'windowPeak',count:8,suppressed:4,lastAnomaly:diagnostic.peaks[0],mainThread:resource.decodedFrameSupply.diagnostics.peaks[0].mainThread}}})
assert.equal(projected.decodedSupply.diagnostics.selection,'windowPeak')
const result={status:'PASS',qualification:'actual source, fixed clocks/worker endpoints; Node/V8 CPU and structuredClone proxy, device scheduling/IPC/physical present remain pending',bounds:{firstSamples:4,peakSamples:4,mainDispatchSamples:64,mainTasks:16},mainCost:{cloning,receive,consumption,frameDiagnosticSnapshot:observation,synchronousMsPerSecond:receive.meanMs*10+consumption.meanMs*4+observation.meanMs},projectedEvidence:projected,sourceSha256:hashes,temporaryPathsCreated:[]}
writeFileSync(path.join(out,'replay.json'),JSON.stringify(result,null,2)+'\n')
console.log(JSON.stringify({status:result.status,bounds:result.bounds,mainCost:result.mainCost}))
diagnostics.dispose()
host.mainDiagnostics.dispose()
assert.equal(timers.size,0)
