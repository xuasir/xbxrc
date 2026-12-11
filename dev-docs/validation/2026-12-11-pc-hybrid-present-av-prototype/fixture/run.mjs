// 从项目根目录运行。只在 127.0.0.1 提供合成媒体页面，测试实例使用单独的应用身份。
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { resolve } from 'node:path'
import { writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'
import { createServer } from 'vite'
import { createHash } from 'node:crypto'
import { createReadStream } from 'node:fs'
import { replaySource } from './replay.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const file = process.argv[3]
const replay = file && replaySource(resolve(file), process.argv.includes('--reference'))
const page = '/dev-docs/validation/2026-12-11-pc-hybrid-present-av-prototype/fixture/' + (replay ? (process.argv.includes('--trial=B') ? 'compare.html?trial=B' : 'compare.html') : 'index.html')
const output = process.argv[2]
let deliver
const result = new Promise(resolve => { deliver = resolve })
const server = await createServer({
  root, configFile: resolve(root, 'vite.config.ts'), logLevel: 'error',
  server: { host: '127.0.0.1', port: 14670, strictPort: true, hmr: false },
  plugins: [{
    name: 'mac-hybrid-loopback',
    configureServer(server) {
      server.middlewares.use((req, res, next) => {
        if (req.url === '/' || req.url === '/index.html') { res.writeHead(302, { Location: page }); res.end(); return }
        if (replay && req.method === 'POST' && req.url?.startsWith('/__replay/')) { void replay.handle(req, res); return }
        if (req.url !== '/__hybrid_result' || req.method !== 'POST') return next()
        let body = ''
        req.on('data', chunk => { body += chunk; if (body.length > 2200000) req.destroy() })
        req.on('end', () => {
          res.end('ok')
          try { deliver(JSON.parse(body)) } catch { deliver({ ok: false, error: 'invalid fixture output' }) }
        })
      })
    },
  }],
})
let child, deadline
try {
  await server.listen()
  const config = { identifier: 'com.xuasir.xbxrc.hybrid-loopback', productName: 'XBXRC Hybrid Loopback',
    app: { security: { capabilities: ['default', { identifier: 'local-loopback-focus', windows: ['main'], permissions: ['core:window:allow-set-focus'] }] }, windows: [{ label: 'main', title: 'XBXRC 本地合成回环', width: 760, height: 480, focus: true, alwaysOnTop: true, backgroundThrottling: 'disabled' }] },
    build: { devUrl: 'http://127.0.0.1:14670' } }
  const compile = spawn('cargo', ['build', '--offline', '-p', 'xbxrc', '--features', 'mac-hybrid'], {
    cwd: root, env: { ...process.env, TAURI_CONFIG: JSON.stringify(config) }, stdio: ['ignore', 'ignore', 'inherit'],
  })
  if ((await once(compile, 'exit'))[0] !== 0) throw new Error('Tauri build failed')
  const bin = resolve(root, process.env.CARGO_TARGET_DIR ?? 'target/browser', 'debug/xbxrc')
  child = spawn(bin, [], { cwd: root, stdio: ['ignore', 'ignore', 'inherit'], env: { ...process.env, XBX_TRACE_MODE: 'off' } })
  const exit = once(child, 'exit').then(([code]) => ({ ok: false, error: 'Tauri exited ' + code }))
  const timeout = new Promise(r => { deadline = setTimeout(() => r({ ok: false, error: 'loopback timeout' }), (replay ? 165000 : 65000)) })
  const report = await Promise.race([result, exit, timeout])
  if (file) {
    const hash = createHash('sha256')
    for await (const chunk of createReadStream(file)) hash.update(chunk)
    report.fileSha256 = hash.digest('hex')
  }
  const json = JSON.stringify(report, null, 2) + '\n'
  if (output) await writeFile(output, json)
  process.stdout.write(replay && output ? JSON.stringify({ ok: report.ok, error: report.error, trials: report.trials?.map(({ frames, ...trial }) => trial), output }) + '\n' : json)
  if (!report.ok) process.exitCode = 1
}
finally {
  clearTimeout(deadline)
  if (child && child.exitCode === null && child.signalCode === null) {
    const exited = once(child, 'exit')
    child.kill('SIGTERM')
    await exited
  }
  await replay?.stop()
  await server.close()
}
