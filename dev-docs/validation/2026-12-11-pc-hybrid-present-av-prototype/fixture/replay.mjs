import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { createInterface } from 'node:readline'
import { fileURLToPath } from 'node:url'

export function replaySource(file, reference) {
  let source, lines
  async function stop() {
    if (!source) return
    const child = source
    source = lines = undefined
    if (child.exitCode !== null || child.signalCode !== null) return
    const exited = once(child, 'exit')
    child.stdin.end('\n')
    const timer = setTimeout(() => child.kill('SIGTERM'), 1000)
    try { await exited } finally { clearTimeout(timer) }
  }
  async function line() {
    const { value, done } = await lines.next()
    if (done) throw new Error('测试发送器提前退出，请检查 GStreamer/PyGObject 输出')
    return JSON.parse(value)
  }
  async function handle(req, res) {
    try {
      let data
      if (req.url === '/__replay/offer') {
        await stop()
        const args = [fileURLToPath(new URL('./replay.py', import.meta.url)), file]
        if (reference) args.push('--reference')
        source = spawn(process.env.GST_PYTHON ?? '/opt/homebrew/bin/python3', args, { stdio: ['pipe', 'pipe', 'inherit'] })
        lines = createInterface({ input: source.stdout })[Symbol.asyncIterator]()
        data = await line()
      } else if (req.url === '/__replay/answer' && source) {
        let text = ''
        for await (const chunk of req) {
          text += chunk
          if (text.length > 65536) throw new Error('SDP 太长')
        }
        source.stdin.write(JSON.stringify({ sdp: text }) + '\n')
        data = await line()
      } else {
        await stop()
        data = { stopped: true }
      }
      res.setHeader('Content-Type', 'application/json')
      res.end(JSON.stringify(data))
    } catch (error) { res.writeHead(500); res.end(String(error)) }
  }
  return { handle, stop }
}
