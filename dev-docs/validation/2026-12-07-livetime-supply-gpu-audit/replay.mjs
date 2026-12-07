// 实际源码机制回放；Promise续体暂停、帧供给和GPU命令属于显式模型。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'

const root=process.cwd()
const out=path.join(root,'dev-docs/validation/2026-12-07-livetime-supply-gpu-audit')
const require=createRequire(path.join(root,'package.json'))
const ts=require('typescript')
const cache=new Map()
const hashes={}
const origin=1796568172634.6
let now=0
let nextTimer=0
const timers=new Map()
const schedule=(fn,delay)=>{ const id=++nextTimer;timers.set(id,{fn,at:now+delay});return id }
function runDue() {
  const due=[...timers].filter(([,t])=>t.at<=now).sort((a,b)=>a[1].at-b[1].at)
  for(const [id,t] of due) { timers.delete(id);t.fn() }
}
function load(file) {
  file=path.resolve(root,file)
  if(cache.has(file))return cache.get(file)
  const source=readFileSync(file,'utf8')
  hashes[path.relative(root,file)]=createHash('sha256').update(source).digest('hex')
  const compiled=ts.transpileModule(source,{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText
  const module={exports:{}}
  cache.set(file,module.exports)
  const localRequire=spec=>{
    const resolved=path.resolve(path.dirname(file),spec)
    return load(existsSync(resolved)?resolved:`${resolved}.ts`)
  }
  vm.runInNewContext(compiled,{module,exports:module.exports,require:localRequire,setTimeout:schedule,clearTimeout:id=>timers.delete(id),
    performance:{now:()=>now,timeOrigin:origin}}, {filename:file})
  return module.exports
}
const {DecodedVideoFrameWorkerSource}=load('src/player/infra/render/decoded-video-frame-worker-source.ts')
const {DecodedFrameObserver}=load('src/player/infra/render/decoded-frame-observer.ts')
const {FrameSupplyDiagnostics}=load('src/player/infra/render/frame-supply-diagnostics.ts')
const {GpuCompletionProbe}=load('src/player/infra/render/gpu-completion-probe.ts')
async function settle() { for(let i=0;i<6;i++)await Promise.resolve() }

async function supplyScenario(kind) {
  now=0
  let deliver
  let closed=0
  let stopped=0
  let locksReleased=0
  const messages=[]
  const reader={read:()=>new Promise(resolve=>{deliver=resolve}),cancel:async()=>deliver({done:true}),releaseLock:()=>locksReleased++}
  class Processor { readable={getReader:()=>reader} }
  const observer=new DecodedFrameObserver()
  const probe=observer.clock.probe(origin)
  observer.clock.accept({...probe,receivedAtEpochMs:origin,sentAtEpochMs:origin},origin)
  const source=new DecodedVideoFrameWorkerSource({MediaStreamTrackProcessor:Processor,postMessage:m=>messages.push(m)})
  source.handle({type:'start',track:{stop:()=>stopped++}})
  const frame={timestamp:1000,duration:16667,format:'NV12',close:()=>closed++}
  if(kind==='main-continuation-delayed') {
    now=10
    deliver({value:frame,done:false})
    // 同一调用栈暂不让Promise续体执行，模拟Main任务/派发等待。
    now=200
    await settle()
  }
  else {
    now=10
    await settle()
    now=200
    deliver({value:frame,done:false})
    await settle()
  }
  const message=messages.find(m=>m.type==='frame')
  assert.ok(message)
  now=201
  observer.accept(frame,()=>{now=201.5},message.timing)
  const snapshot=observer.snapshot()
  const result={scenario:kind,engineFrameReadyModelMs:kind==='main-continuation-delayed'?10:200,
    readStartedAtMs:message.timing.readStartedAtEpochMs-origin,readFinishedAtMs:message.timing.readFinishedAtEpochMs-origin,
    sentAtMs:message.timing.sentAtEpochMs-origin,readWaitMs:snapshot.timing.readWait.maxMs,
    pendingWaitMs:snapshot.timing.pendingWait.maxMs,transferMs:snapshot.timing.transfer.maxMs,consumeMs:snapshot.timing.consume.maxMs}
  source.handle({type:'stop'})
  await settle()
  frame.close()
  observer.dispose()
  assert.equal(stopped,1)
  assert.equal(locksReleased,1)
  assert.equal(closed,1)
  return result
}
const supply=[await supplyScenario('main-continuation-delayed'),await supplyScenario('browser-frame-supply-delayed')]
assert.equal(supply[0].readWaitMs,200)
for(const k of ['readStartedAtMs','readFinishedAtMs','sentAtMs','readWaitMs','pendingWaitMs','transferMs','consumeMs'])assert.equal(supply[0][k],supply[1][k])

const diagnostics=new FrameSupplyDiagnostics()
diagnostics.record({sequence:1,atMs:0,startup:false,reasons:['readWait'],times:[origin,origin+35,origin+35,origin+36,origin+36.5,0,0]})
diagnostics.record({sequence:2,atMs:500,startup:false,reasons:['readWait'],times:[origin+300,origin+500,origin+500,origin+501,origin+501.5,0,0]})
const d=diagnostics.snapshot()
assert.equal(d.count,2)
assert.equal(d.suppressed,1)
assert.equal(d.samples.length,1)
assert.equal(d.samples[0].sequence,1)
diagnostics.dispose()

now=0
const commands=['draw-A']
let prefix=[]
let flushes=0
let closedFences=0
let waits=[]
const gl={SYNC_GPU_COMMANDS_COMPLETE:1,TIMEOUT_EXPIRED:2,ALREADY_SIGNALED:3,CONDITION_SATISFIED:4,WAIT_FAILED:5,
  fenceSync:()=>{prefix=[...commands];return {}},flush:()=>flushes++,clientWaitSync:(_sync,flags,timeout)=>{waits.push({flags,timeout});return 3},deleteSync:()=>closedFences++}
const gpu=new GpuCompletionProbe(gl,()=>now,0)
gpu.submit(0)
now=2
commands.push('draw-B')
gpu.submit(2)
runDue()
now=6
runDue()
const completion=gpu.snapshot()
assert.deepEqual(prefix,['draw-A','draw-B'])
assert.equal(completion.latest.submittedAtMs,0)
assert.equal(completion.latest.insertedAtMs,2)
assert.equal(completion.latest.upperBoundMs,6)
assert.deepEqual(waits,[{flags:0,timeout:0}])
gpu.dispose()
assert.equal(closedFences,1)
assert.equal(flushes,1)
assert.equal(timers.size,0)

const result={status:'PASS',qualification:'actual source with synthetic scheduling and command-prefix models; device root cause remains qualified',
  supplyBoundary:{cases:supply,conclusion:'Reader readWait includes both frame readiness and Main Promise continuation delay; short post-read transfer cannot distinguish the two'},
  diagnosticSampling:{count:d.count,suppressed:d.suppressed,retainedSequence:d.samples[0].sequence,retainedReadWaitMs:35,suppressedReadWaitMs:200,taskState:d.taskState},
  gpuFencePrefix:{triggeredBy:'draw-A',commandsBeforeFence:prefix,latest:completion.latest,flushes,waits,qualification:'asynchronously inserted fence covers the preceding GL command prefix; its timestamps identify the triggering submit and insertion'},
  sourceSha256:hashes,temporaryPathsCreated:[],validationRepairs:['historical compact supply fields may be absent before observations become available; maximum calculations select populated values']}
writeFileSync(path.join(out,'replay.json'),JSON.stringify(result,null,2)+'\n')
console.log(JSON.stringify({status:result.status,supply:result.supplyBoundary,sampling:result.diagnosticSampling,gpu:result.gpuFencePrefix}))
