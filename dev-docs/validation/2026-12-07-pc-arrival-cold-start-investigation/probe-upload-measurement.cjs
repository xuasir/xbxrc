// 直接加载现有 TS 实现；受控时钟用于证明计时边界，设备耗时沿原日志解释。
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const assert = require('node:assert/strict')
const { createRequire } = require('node:module')
const ts = require('typescript')

const root = path.resolve(__dirname, '../../..')
let now = 100
const context = vm.createContext({
  performance: { timeOrigin: 0, now: () => now },
  console, setTimeout, clearTimeout, AbortController, queueMicrotask,
})
const cache = new Map()
function load(filename) {
  if (cache.has(filename))
    return cache.get(filename).exports
  const module = { exports: {} }
  cache.set(filename, module)
  const compiled = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
    fileName: filename,
  }).outputText
  function localRequire(id) {
    if (!id.startsWith('.'))
      return createRequire(filename)(id)
    const base = path.resolve(path.dirname(filename), id)
    const found = [base, `${base}.ts`, `${base}.js`, path.join(base, 'index.ts')]
      .find(candidate => fs.existsSync(candidate) && fs.statSync(candidate).isFile())
    assert.ok(found, `module: ${id}`)
    return load(found)
  }
  const fn = vm.runInContext(`(function(require,module,exports){${compiled}\n})`, context, { filename })
  fn(localRequire, module, module.exports)
  return module.exports
}

const { WebGLFrameProcessor } = load(path.join(root, 'src/player/infra/render/webgl-frame-processor.ts'))
const { WebglRuntimeGuard } = load(path.join(root, 'src/player/infra/render/webgl-runtime-guard.ts'))

function run(texMs, errorMs) {
  now = 100
  let uploads = 0
  let queries = 0
  let firstReady = 0
  const frame = { displayWidth: 2560, displayHeight: 1440 }
  const source = {
    requestRender: () => 1,
    cancel: () => {},
    renderSource: frame,
    lastRenderFrame: { videoGeneration: 1, localSequence: 1, receivedAtMs: now },
    renderSupply: {},
  }
  const canvas = { width: 2560, height: 1440 }
  const surface = {
    canvas, source,
    sourceSize: () => ({ width: 2560, height: 1440 }),
    setStyle: () => {},
    connected: () => true,
    remove: () => {},
    requestCaptureDraw: () => 1,
    cancelCaptureDraw: () => {},
    capture: () => null,
  }
  const processor = new WebGLFrameProcessor(surface)
  const gl = {
    TEXTURE_2D: 1, RGBA: 2, UNSIGNED_BYTE: 3, FRAMEBUFFER: 4, TRIANGLES: 5, NO_ERROR: 0,
    bindTexture: () => {}, bindFramebuffer: () => {}, useProgram: () => {}, drawArrays: () => {},
    texImage2D: () => { now += ++uploads === 1 ? texMs : 1 },
    getError: () => { now += ++queries === 1 ? errorMs : 0; return 0 },
  }
  const guard = Object.create(WebglRuntimeGuard.prototype)
  Object.assign(guard, {
    gl, checkedAtMs: -Infinity, errorChecks: 0,
    timer: { begin: () => {}, end: () => {}, submitted: () => {} },
  })
  Object.assign(processor, {
    gl, guard, program: {}, videoTexture: {},
    currentSourceWidth: 2560, currentSourceHeight: 1440,
    currentOutputWidth: 2560, currentOutputHeight: 1440,
    refresh: () => {}, drawThroughSharpenTarget: () => false,
    onFrameReady: () => { firstReady++ },
  })
  processor.renderFrame()
  const cold = processor.drawObservation.snapshotCounters()
  now += 17
  source.lastRenderFrame = { videoGeneration: 1, localSequence: 2, receivedAtMs: now }
  processor.renderFrame()
  const warm = processor.drawObservation.snapshotCounters()
  const result = {
    injectedTexImageMs: texMs,
    injectedFirstGetErrorMs: errorMs,
    reportedColdUploadMs: cold.uploadDurationTotalMs,
    reportedColdDrawMs: cold.drawDurationTotalMs,
    reportedColdSubmitMs: cold.submitDurationTotalMs,
    reportedWarmUploadMs: warm.uploadDurationTotalMs - cold.uploadDurationTotalMs,
    uploads, queries, firstReady,
  }
  assert.equal(result.reportedColdUploadMs, texMs + errorMs)
  assert.equal(result.reportedColdSubmitMs, 0)
  assert.equal(result.reportedWarmUploadMs, 1)
  assert.equal(result.queries, 1)
  assert.equal(result.firstReady, 1)
  return result
}

const results = [run(406, 0), run(0, 406), run(200, 206)]
assert.ok(results.every(result => result.reportedColdUploadMs === 406))
process.stdout.write(`${JSON.stringify({
  status: 'PASS',
  qualification: '实际源码与受控调用耗时，证明upload包含首次getError；设备内部分配需独立计时。',
  results,
}, null, 2)}\n`)
