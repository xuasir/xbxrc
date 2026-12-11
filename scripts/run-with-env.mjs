import { spawn } from 'node:child_process'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const require = createRequire(import.meta.url)
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const args = [...process.argv.slice(2)]
const env = { ...process.env }

// Windows 的 cmd.exe 不支持 `NAME=VALUE command` 前缀，统一在这里注入构建变量。
while (/^[^=]+=/.test(args[0] ?? '')) {
  const [name, ...value] = args.shift().split('=')
  env[name] = value.join('=')
}

if (args[0] !== 'tauri') {
  console.error('用法: node scripts/run-with-env.mjs [NAME=VALUE ...] tauri <args>')
  process.exit(2)
}

const cliManifest = require.resolve('@tauri-apps/cli/package.json')
const cliEntry = path.join(path.dirname(cliManifest), require(cliManifest).bin.tauri)
const child = spawn(process.execPath, [cliEntry, ...args.slice(1)], {
  cwd: root,
  env,
  stdio: 'inherit',
})

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => child.kill(signal))
}
child.on('error', (error) => {
  console.error(error.message)
  process.exit(1)
})
child.on('exit', (code) => process.exit(code ?? 1))
