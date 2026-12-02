import type { RenderCapturePixels } from './render-worker-protocol'
import { flipPixelRows, readWebglDefaultFramebufferToPixels } from './webgl-frame-capture'

/** 单PBO/fence截图：绘制turn提交，零等待轮询，有界期限与取消共同释放资源。 */
export class WebglAsyncCapture {
  private cancelFlight?: () => void
  private buffer?: WebGLBuffer
  private fence?: WebGLSync
  private bytes = 0
  private mode: 'pbo' | 'sync' = 'sync'
  private requests = 0
  private completed = 0
  private timeouts = 0
  private failures = 0
  private cpuReadbackMaxMs = 0
  private waitMaxMs = 0

  read(gl: WebGL2RenderingContext, width: number, height: number, signal?: AbortSignal): Promise<RenderCapturePixels | null> {
    if (signal?.aborted || this.cancelFlight)
      return Promise.resolve(null)
    this.requests++
    const capable = ['createBuffer', 'bindBuffer', 'bufferData', 'readPixels', 'fenceSync', 'clientWaitSync', 'getBufferSubData', 'getParameter', 'deleteBuffer', 'deleteSync', 'flush'].every(key => typeof gl[key as keyof WebGL2RenderingContext] === 'function')
    if (!capable) {
      this.mode = 'sync'
      const startedAt = performance.now()
      try {
        const frame = readWebglDefaultFramebufferToPixels(gl, width, height)
        this.completed++
        return Promise.resolve(frame)
      }
      catch {
        this.failures++
        return Promise.resolve(null)
      }
      finally { this.cpuReadbackMaxMs = Math.max(this.cpuReadbackMaxMs, performance.now() - startedAt) }
    }
    this.mode = 'pbo'
    const startedAt = performance.now()
    let previous: WebGLBuffer | null = null
    try {
      previous = gl.getParameter(gl.PIXEL_PACK_BUFFER_BINDING)
      this.buffer = gl.createBuffer() ?? undefined
      if (!this.buffer)
        throw new Error('capturePboUnavailable')
      this.bytes = width * height * 4
      gl.bindBuffer(gl.PIXEL_PACK_BUFFER, this.buffer)
      gl.bufferData(gl.PIXEL_PACK_BUFFER, this.bytes, gl.STREAM_READ)
      gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, 0)
      if (typeof gl.getError === 'function' && gl.getError() !== gl.NO_ERROR)
        throw new Error('captureReadbackRejected')
      this.fence = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0) ?? undefined
      if (!this.fence)
        throw new Error('captureFenceUnavailable')
      gl.flush()
    }
    catch {
      this.failures++
      this.release(gl)
      return Promise.resolve(null)
    }
    finally {
      try {
        gl.bindBuffer(gl.PIXEL_PACK_BUFFER, previous)
      }
      catch { /* 上下文失效交由既有renderer故障通道处理。 */ }
      this.cpuReadbackMaxMs = Math.max(this.cpuReadbackMaxMs, performance.now() - startedAt)
    }
    return new Promise((resolve) => {
      let timer: ReturnType<typeof setTimeout> | undefined
      let settled = false
      const finish = (frame: RenderCapturePixels | null) => {
        if (settled)
          return
        settled = true
        clearTimeout(timer)
        signal?.removeEventListener('abort', abort)
        this.cancelFlight = undefined
        this.waitMaxMs = Math.max(this.waitMaxMs, performance.now() - startedAt)
        this.release(gl)
        resolve(frame)
      }
      function abort(): void {
        finish(null)
      }
      this.cancelFlight = abort
      signal?.addEventListener('abort', abort, { once: true })
      const poll = () => {
        try {
          if (signal?.aborted) {
            finish(null)
            return
          }
          const status = gl.clientWaitSync(this.fence!, 0, 0)
          if (status === gl.ALREADY_SIGNALED || status === gl.CONDITION_SATISFIED) {
            const cpuAt = performance.now()
            const pixels = new Uint8ClampedArray(this.bytes)
            const binding = gl.getParameter(gl.PIXEL_PACK_BUFFER_BINDING)
            try {
              gl.bindBuffer(gl.PIXEL_PACK_BUFFER, this.buffer!)
              gl.getBufferSubData(gl.PIXEL_PACK_BUFFER, 0, pixels)
            }
            finally { gl.bindBuffer(gl.PIXEL_PACK_BUFFER, binding) }
            flipPixelRows(pixels, width * 4, height)
            this.cpuReadbackMaxMs = Math.max(this.cpuReadbackMaxMs, performance.now() - cpuAt)
            this.completed++
            finish({ width, height, pixels })
          }
          else if (status === gl.WAIT_FAILED) {
            this.failures++
            finish(null)
          }
          else if (performance.now() - startedAt >= 250) {
            this.timeouts++
            finish(null)
          }
          else {
            timer = setTimeout(poll, 4)
          }
        }
        catch {
          this.failures++
          finish(null)
        }
      }
      timer = setTimeout(poll, 4)
    })
  }

  private release(gl: WebGL2RenderingContext): void {
    const fence = this.fence
    const buffer = this.buffer
    this.fence = this.buffer = undefined
    this.bytes = 0
    try {
      if (fence)
        gl.deleteSync(fence)
    }
    catch { /* 句柄归属已撤销，context失效时继续完成取消。 */ }
    try {
      if (buffer)
        gl.deleteBuffer(buffer)
    }
    catch { /* 句柄归属已撤销，context失效时继续完成取消。 */ }
  }

  dispose(): void { this.cancelFlight?.() }

  snapshot() {
    return { mode: this.mode, pending: Number(this.cancelFlight !== undefined), gpuObjects: Number(this.buffer !== undefined) + Number(this.fence !== undefined), allocatedBytes: this.bytes, requests: this.requests, completed: this.completed, timeouts: this.timeouts, failures: this.failures, cpuReadbackMaxMs: this.cpuReadbackMaxMs, waitMaxMs: this.waitMaxMs }
  }
}
