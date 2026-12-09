/** 媒体时间差分优先、帧时长补充节拍；连续取证后使用两帧预算。 */
export class FrameDeliveryBudget {
  private previousTimestamp?: number
  private source?: 'timestamp' | 'duration'
  private intervals: number[] = []
  budgetMs = 50
  periodMs?: number

  snapshot(): { source: 'timestamp' | 'duration' | 'unknown', samples: number, qualified: boolean } {
    return { source: this.source ?? 'unknown', samples: this.intervals.length, qualified: this.intervals.length >= 6 && Math.max(...this.intervals) / Math.min(...this.intervals) <= 1.15 }
  }

  observe(timestampUs: number, durationUs?: number | null): number {
    const previous = this.previousTimestamp
    this.previousTimestamp = Number.isFinite(timestampUs) && timestampUs >= 0 ? timestampUs : undefined
    const timestampIntervalMs = previous !== undefined && this.previousTimestamp !== undefined ? (timestampUs - previous) / 1000 : undefined
    // 恒定或缺失时间戳允许duration补证；回退和跳变继续回到保守预算。
    const source = timestampIntervalMs !== undefined && timestampIntervalMs !== 0 ? 'timestamp' : 'duration'
    const intervalMs = source === 'timestamp' ? timestampIntervalMs! : (durationUs ?? 0) / 1000
    if (!Number.isFinite(intervalMs) || intervalMs <= 5 || intervalMs >= 100) {
      this.source = undefined
      this.intervals = []
      this.budgetMs = 50
      this.periodMs = undefined
      return this.budgetMs
    }
    if (this.source !== source) {
      this.source = source
      this.intervals = []
    }
    this.intervals.push(intervalMs)
    if (this.intervals.length > 8)
      this.intervals.shift()
    const min = Math.min(...this.intervals)
    const max = Math.max(...this.intervals)
    this.periodMs = this.intervals.length >= 6 && max / min <= 1.15 ? max : undefined
    this.budgetMs = this.periodMs === undefined ? 50 : Math.max(20, Math.min(50, this.periodMs * 2))
    return this.budgetMs
  }
}
