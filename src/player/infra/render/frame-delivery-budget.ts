/** 连续媒体时间证明源节拍后使用两帧预算；缺证、跳变和稀疏供给回到50ms。 */
export class FrameDeliveryBudget {
  private previousTimestamp?: number
  private intervals: number[] = []
  budgetMs = 50

  observe(timestampUs: number): number {
    const previous = this.previousTimestamp
    this.previousTimestamp = Number.isFinite(timestampUs) && timestampUs >= 0 ? timestampUs : undefined
    const intervalMs = previous !== undefined && this.previousTimestamp !== undefined ? (timestampUs - previous) / 1000 : 0
    if (intervalMs <= 5 || intervalMs >= 100) {
      this.intervals = []
      this.budgetMs = 50
      return this.budgetMs
    }
    this.intervals.push(intervalMs)
    if (this.intervals.length > 8)
      this.intervals.shift()
    const min = Math.min(...this.intervals)
    const max = Math.max(...this.intervals)
    this.budgetMs = this.intervals.length >= 6 && max / min <= 1.15 ? Math.max(20, Math.min(50, max * 2)) : 50
    return this.budgetMs
  }
}
