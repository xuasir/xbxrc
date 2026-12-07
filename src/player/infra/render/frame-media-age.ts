/** 同代媒体时钟相对最近最佳交付的新增等待；固定历史约束源时钟漂移。 */
export class FrameMediaAge {
  private previousTimestampMs?: number
  private previousAtMs?: number
  private samples = 0
  private readonly offsets = new Float64Array(64)
  private readonly times = new Float64Array(64)
  private cursor = 0
  private count = 0
  private lastAnchorAtMs = -Infinity
  private latest: { state: 'unknown' | 'warming' | 'relative', lowerBoundMs?: number, catchup?: boolean, timestampUs?: number, observedAtMs: number } = { state: 'unknown', observedAtMs: 0 }

  observe(timestampUs: number, atMs: number) {
    const timestampMs = timestampUs / 1000
    const stepMs = this.previousTimestampMs === undefined ? undefined : timestampMs - this.previousTimestampMs
    const localStepMs = this.previousAtMs === undefined ? undefined : atMs - this.previousAtMs
    const invalid = !Number.isFinite(timestampMs) || timestampMs < 0 || !Number.isFinite(atMs)
    const discontinuous = (stepMs !== undefined && (stepMs <= 5 || stepMs >= 100))
      || (this.previousAtMs !== undefined && (atMs < this.previousAtMs || atMs - this.previousAtMs > 1500))
    if (invalid || discontinuous) {
      this.samples = this.count = this.cursor = 0
      this.lastAnchorAtMs = -Infinity
    }
    this.previousTimestampMs = invalid ? undefined : timestampMs
    this.previousAtMs = invalid ? undefined : atMs
    if (invalid || discontinuous) {
      this.latest = { state: 'unknown', timestampUs: invalid ? undefined : timestampUs, observedAtMs: atMs }
      return this.latest
    }
    this.samples++
    const offset = atMs - timestampMs
    let minimum = offset
    for (let i = 0; i < this.count; i++) {
      if (atMs - this.times[i]! <= 6000)
        minimum = Math.min(minimum, this.offsets[i]!)
    }
    // 保存100ms间隔的锚点；更佳交付可立即替换当前槽。
    if (atMs - this.lastAnchorAtMs >= 100) {
      this.offsets[this.cursor] = offset
      this.times[this.cursor] = atMs
      this.cursor = (this.cursor + 1) % 64
      this.count = Math.min(64, this.count + 1)
      this.lastAnchorAtMs = atMs
    }
    else {
      const index = (this.cursor + 63) % 64
      if (offset < this.offsets[index]!) {
        this.offsets[index] = offset
        this.times[index] = atMs
      }
    }
    this.latest = { state: this.samples >= 6 ? 'relative' : 'warming', lowerBoundMs: this.samples >= 6 ? Math.max(0, offset - minimum) : undefined, catchup: this.samples >= 6 && localStepMs !== undefined && stepMs !== undefined && localStepMs < stepMs / 4, timestampUs, observedAtMs: atMs }
    return this.latest
  }

  snapshot() { return { ...this.latest } }
}
