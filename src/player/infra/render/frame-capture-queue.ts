/** 截图等待项随取消或资源销毁结算；同一绘制批次只做一次 GPU 读回。 */
export class FrameCaptureQueue<Frame = HTMLCanvasElement> {
  private readonly pending = new Set<(frame: Frame | null) => void>()
  private completing = false
  private generation = 0

  get size(): number {
    return this.pending.size
  }

  request(signal?: AbortSignal): Promise<Frame | null> {
    if (signal?.aborted)
      return Promise.resolve(null)
    return new Promise((resolve) => {
      const finish = (frame: Frame | null) => {
        this.pending.delete(finish)
        signal?.removeEventListener('abort', abort)
        resolve(frame)
      }
      function abort(): void {
        finish(null)
      }
      this.pending.add(finish)
      signal?.addEventListener('abort', abort, { once: true })
    })
  }

  complete(read: () => Frame | null | Promise<Frame | null>): void {
    if (this.size === 0 || this.completing)
      return
    const generation = this.generation
    try {
      const frame = read()
      if (frame && typeof (frame as Promise<Frame>).then === 'function') {
        this.completing = true
        void Promise.resolve(frame).catch(() => null).then((result) => {
          if (generation === this.generation) {
            this.completing = false
            this.settle(result)
          }
        })
      }
      else {
        this.settle(frame as Frame | null)
      }
    }
    catch { this.settle(null) }
  }

  cancel(): void {
    ++this.generation
    this.completing = false
    this.settle(null)
  }

  private settle(frame: Frame | null): void {
    for (const finish of [...this.pending])
      finish(frame)
  }
}
