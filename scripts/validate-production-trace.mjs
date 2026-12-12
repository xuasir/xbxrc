import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

// 用单个测试文件固定成本测量条件，避免全量测试和编译任务共享 CPU。
const root = fileURLToPath(new URL('../', import.meta.url))
const browserBudget = fileURLToPath(new URL('../src/streaming/runtime/production-trace-budget.test.ts', import.meta.url))
// native 分支沿用 Rust 权威 Trace 预算测试；main 的浏览器测量入口继续复用。
const nativeBudget = !existsSync(browserBudget)
const command = nativeBudget ? 'cargo' : process.execPath
const args = nativeBudget ? [
  'test', '-p', 'xbxrc', '--lib', '--features', 'pure-native',
  'native_layered_trace_records_stay_within_4096_byte_budget',
] : [
  fileURLToPath(new URL('../node_modules/vitest/vitest.mjs', import.meta.url)),
  'run', 'src/streaming/runtime/production-trace-budget.test.ts',
]
const result = spawnSync(command, args, { cwd: root, env: { ...process.env, PRODUCTION_TRACE_VERIFY_COST: '1' }, stdio: 'inherit' })
if (result.error) throw result.error
process.exitCode = result.status ?? 1
