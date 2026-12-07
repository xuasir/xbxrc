// 原manifest通过当前发布实现回放；统计样本仅补齐原有代次与采样时钟。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'
import { gunzipSync } from 'node:zlib'

const root = path.resolve(import.meta.dirname, '../../..')
const out = import.meta.dirname
const require = createRequire(path.join(root, 'package.json'))
const ts = require('typescript')
const cache = new Map()
const hashes = {}
function load(file) {
  file = path.resolve(root, file)
  if (cache.has(file)) return cache.get(file)
  const source = readFileSync(file, 'utf8')
  hashes[path.relative(root, file)] = createHash('sha256').update(source).digest('hex')
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText
  const module = { exports: {} }
  cache.set(file, module.exports)
  const localRequire = (spec) => {
    const resolved = path.resolve(path.dirname(file), spec)
    return load(existsSync(resolved) ? resolved : `${resolved}.ts`)
  }
  vm.runInNewContext(compiled, { module, exports: module.exports, require: localRequire, TextEncoder, Date, performance: { timeOrigin: 0 } }, { filename: file })
  return module.exports
}

const { createBrowserPlaybackTrace } = load('src/streaming/runtime/browser-playback-trace.ts')
const previous = JSON.parse(readFileSync(path.join(root, 'dev-docs/validation/2026-12-07-livetime-additional-timing/facts.json')))
const windows = previous.windows.map((window) => {
  const gzip = readFileSync(path.join(root, `dev-docs/validation/2026-12-07-livetime-diagnosis/${window.id}/runtime-trace.jsonl.gz`))
  assert.equal(createHash('sha256').update(gzip).digest('hex'), window.sourceSha256)
  const manifests = gunzipSync(gzip).toString('utf8').trim().split('\n').map(line => JSON.parse(line)).filter(row => row.event === 'playbackObservationManifest')
  assert.equal(manifests.length, window.manifestRows)
  let current
  let capturing = false
  let anchor
  const retainedSeq = []
  const expectedSeq = []
  let previousStamp
  const trace = createBrowserPlaybackTrace({
    enabled: () => true,
    now: () => current.clock.monotonicMs,
    trace: () => ({ profile: 'production' }),
    facts: () => ({ ...current, expectedFps: current.configuration.expectedFps, networkState: 'unknown', recoveryCause: 'unknown', controlChannelState: 'unavailable' }),
    write: (event) => {
      if (capturing && event === 'playbackObservationManifest') retainedSeq.push(anchor)
      return true
    },
  })
  current = manifests[0].payload
  trace.begin()
  capturing = true
  for (const row of manifests) {
    current = row.payload
    anchor = row.seq
    const audioWindow = current.cadence.decodedSupplyMs === 2000
    const { observedSourceFps: _fps, ...capabilities } = current.capabilities
    const stamp = JSON.stringify([current.configuration, capabilities, 'production', current.peerGeneration, current.videoGeneration, current.rendererGeneration, current.visibility, audioWindow])
    if (stamp !== previousStamp) expectedSeq.push(anchor)
    previousStamp = stamp
    trace.observe({
      sample: { sampleId: `${window.id}:${anchor}`, peerGeneration: current.peerGeneration, sampledAtMs: current.clock.monotonicMs, connectionState: 'connected' },
      stats: { statsSampleId: `${window.id}:${anchor}`, statsVideoGeneration: current.videoGeneration, rendererGeneration: current.rendererGeneration, audioStats: audioWindow ? { recoveryWindow: {} } : undefined },
    })
  }
  assert.deepEqual(retainedSeq, expectedSeq)
  return { label: window.label, id: window.id, sourceSha256: window.sourceSha256, original: manifests.length, retained: retainedSeq.length, suppressed: manifests.length - retainedSeq.length, retainedSeq }
})
const result = {
  qualification: '历史manifest观测通过当前TS发布实现回放；最小统计样本仅提供原代次/时钟/音频采样档位，设备运行与缓冲收益待新日志验收。保留全部配置、能力、源时钟、代次和采样档位变化，仅忽略连续observedSourceFps数值。',
  original: windows.reduce((sum, value) => sum + value.original, 0),
  retained: windows.reduce((sum, value) => sum + value.retained, 0),
  windows,
  sourceSha256: hashes,
}
assert.equal(result.original, 225)
writeFileSync(path.join(out, 'manifest-replay.json'), `${JSON.stringify(result, null, 2)}\n`)
process.stdout.write(`${JSON.stringify({ original: result.original, retained: result.retained, windows: windows.map(({ label, original, retained }) => ({ label, original, retained })) })}\n`)
