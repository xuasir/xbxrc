// 离线执行仓库当前实现；输入是标明的机制模型，输出保持设备证据资格。
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import vm from 'node:vm'

const root = process.cwd()
const require = createRequire(path.join(root, 'package.json'))
const ts = require('typescript')
const cache = new Map()
const hashes = {}
function load(relative) {
  const file = path.resolve(root, relative)
  if (cache.has(file)) return cache.get(file)
  const source = readFileSync(file, 'utf8')
  hashes[path.relative(root, file)] = createHash('sha256').update(source).digest('hex')
  const compiled = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText
  const module = { exports: {} }
  cache.set(file, module.exports)
  const localRequire = spec => load(path.relative(root, path.resolve(path.dirname(file), `${spec}.ts`)))
  vm.runInNewContext(compiled, { module, exports: module.exports, require: localRequire }, { filename: file })
  return module.exports
}

const { FramePacer } = load('src/player/infra/render/frame-pacer.ts')
const { FrameDeliveryBudget } = load('src/player/infra/render/frame-delivery-budget.ts')
const { rendererSubmitAge } = load('src/player/app/stats/renderer-submit-age.ts')
const { BrowserRenderHealth, resolveBrowserRenderCause } = load('src/streaming/runtime/browser-render-health.ts')

const burst = Array.from({ length: 12 }, (_, i) => 200 + i)
const fast = new FramePacer()
const slow = new FramePacer()
slow.setTargetFps(30)
const admitted60 = burst.filter(t => fast.admit(t)).length
const admitted30 = burst.filter(t => slow.admit(t)).length
assert.equal(admitted60, 12)
assert.equal(admitted30, 1)

const uniform = new FrameDeliveryBudget()
const irregular = new FrameDeliveryBudget()
let timestamp = 0
for (let i = 0; i < 16; i++) {
  uniform.observe(i * 1e6 / 60)
  timestamp += (i % 2 ? 19 : 14) * 1000
  irregular.observe(timestamp)
}
assert.ok(Math.abs(uniform.budgetMs - 1000 / 30) < 1e-8)
assert.equal(irregular.budgetMs, 50)

function stats(at) {
  return {
    statsObservationState: 'fresh', statsSampleId: `model:${at}`, statsSampledAtMs: at,
    rendererKind: 'webgl2', rendererFrameSource: 'main-thread', rendererTargetFps: 60,
    inboundVideoFps: 60, decodeFps: 60, callbackFps: 0, rendererSubmitFps: 0,
    rendererSubmitAgeMs: 200, rendererLatestVideoSequence: 100, rendererSubmittedVideoSequence: 100,
    browserStatsWindows: { short: {
      inboundFpsAvg: 60, decodeFpsAvg: 60, callbackFpsAvg: 60, rendererSubmitFpsAvg: 60,
      rendererCoverageMs: 3000, receivedCoverageMs: 3000, decodeCoverageMs: 3000,
    } },
  }
}
const cause = resolveBrowserRenderCause(stats(4000))
assert.equal(cause, 'renderStable')
const health = new BrowserRenderHealth()
let recommendations = 0
for (let at = 3000; at <= 10000; at += 250)
  recommendations += Number(Boolean(health.observe(stats(at), at)))
assert.equal(recommendations, 0)
assert.equal(health.fallback, false)

const snapshot = {
  resources: { lastDrawAtMs: 195, execution: { mode: 'window-read-worker-render', observedAtMs: 200 } },
}
const fresh = rendererSubmitAge(snapshot, 250)
const stale = rendererSubmitAge(snapshot, 1000)
assert.equal(fresh.ageMs, 5)
assert.equal(stale.ageMs, 805)

const result = {
  status: 'PASS', qualification: 'synthetic mechanism replay against current repository sources; device causality stays in offline-facts.json',
  cases: {
    burstAdmission: { candidateTimesMs: burst, admitted60, admitted30, conclusion: '60fps admits every candidate in an 11ms burst' },
    deliveryBudget: { uniform60Ms: uniform.budgetMs, alternating14And19Ms: irregular.budgetMs, conclusion: 'cadence instability retains the 50ms fallback budget' },
    shortWindowMask: { pauseMs: 200, threeSecondMeanAfterCatchupFps: 60, latestCandidateOutstanding: false, cause, recommendations, fallback: health.fallback },
    submitAgeClock: { fresh, stale, conclusion: 'fresh samples use Worker time; stale samples use Main time and require snapshot-age qualification' },
  },
  sourceSha256: hashes,
}
writeFileSync(path.join(root, 'dev-docs/validation/2026-12-07-livetime-deep-diagnosis/mechanism-replay.json'), `${JSON.stringify(result, null, 2)}\n`)
console.log(JSON.stringify({ status: result.status, cases: Object.keys(result.cases), sourceFiles: Object.keys(hashes).length }))
