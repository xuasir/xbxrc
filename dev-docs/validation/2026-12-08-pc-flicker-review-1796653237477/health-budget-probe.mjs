// 在仓库根目录运行；只读取原日志与当前实际压缩函数，控制分支注入单个合法字段。
import fs from 'node:fs'
import zlib from 'node:zlib'
import ts from 'typescript'

const source = fs.readFileSync('src/shared/diagnostics/production-health-budget.ts', 'utf8')
const javascript = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText
const { compactProductionHealth } = await import(`data:text/javascript;base64,${Buffer.from(javascript).toString('base64')}`)
const directory = 'dev-docs/validation/2026-12-08-pc-flicker-review-1796653237477'
const rows = zlib.gunzipSync(fs.readFileSync(`${directory}/runtime-trace.jsonl.gz`))
  .toString().trim().split('\n').map(JSON.parse)
const health = rows.filter(row => row.event === 'browserPlaybackHealthObserved')
const measure = (row, payload) => Buffer.byteLength(JSON.stringify({
  event: row.event, sessionId: '12345678-1234-1234-1234-123456789012',
  category: row.category, importance: row.importance, dimension: row.dimension, payload,
}))
const published = health.map(row => ({ seq: row.seq, bytes: measure(row, compactProductionHealth(row.payload)) }))
  .sort((a, b) => b.bytes - a.bytes)
const row = health.find(item => item.seq === published[0].seq)
const payload = structuredClone(row.payload)
payload.renderer.gpuTiming.completion.failureReason = 'gpuCompletionDeadlineExceeded'
console.log(JSON.stringify({
  qualification: 'Published rows reserialized with real-length session UUID; optional completion failure reason is a controlled branch injection. Lost original payloads are unavailable.',
  producerLimitBytes: 3840,
  largestPublishedReconstructed: published.slice(0, 3),
  withCompletionFailureReason: { seq: row.seq, bytes: measure(row, compactProductionHealth(payload)) },
  compactIsIdempotent: JSON.stringify(compactProductionHealth(payload)) === JSON.stringify(compactProductionHealth(compactProductionHealth(payload))),
}, null, 2))
