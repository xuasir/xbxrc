import type { FrameSupplyAnomaly, FrameSupplyDiagnosticsObservation, FrameSupplyPeak } from '../../domain/media'

/** 首异常与窗口峰值各四项；longtask 独立回调在快照时关联。 */
export class FrameSupplyDiagnostics {
  private readonly anomalies: FrameSupplyAnomaly[] = []
  private readonly peaks: FrameSupplyPeak[] = []
  private readonly tasks: Array<{ atMs: number, durationMs: number }> = []
  private observer?: PerformanceObserver
  private nextSampleAtMs = -Infinity
  private count = 0
  private suppressed = 0
  private taskState: 'unavailable' | 'observing' | 'failed' | 'stopped' = 'unavailable'

  constructor() {
    try {
      if (typeof PerformanceObserver === 'function' && PerformanceObserver.supportedEntryTypes?.includes('longtask')) {
        this.observer = new PerformanceObserver((list) => {
          if (this.taskState === 'stopped')
            return
          for (const entry of list.getEntries()) {
            this.tasks.push({ atMs: entry.startTime, durationMs: entry.duration })
            if (this.tasks.length > 8)
              this.tasks.shift()
          }
        })
        this.observer.observe({ type: 'longtask' })
        this.taskState = 'observing'
      }
    }
    catch { this.taskState = 'failed' }
  }

  record(value: FrameSupplyAnomaly): void {
    if (this.taskState === 'stopped' || !value.reasons.length)
      return
    this.count++
    const peak = this.peaks.at(-1)
    if (value.atMs < this.nextSampleAtMs && peak) {
      this.suppressed++
      if (this.severity(value) > this.severity(peak))
        this.peaks[this.peaks.length - 1] = { ...value, windowStartMs: peak.windowStartMs, windowEndMs: peak.windowEndMs, closed: false }
      return
    }
    this.nextSampleAtMs = value.atMs + 1000
    this.anomalies.push(value)
    this.peaks.push({ ...value, windowStartMs: value.atMs, windowEndMs: this.nextSampleAtMs, closed: false })
    if (this.anomalies.length > 4)
      this.anomalies.shift()
    if (this.peaks.length > 4)
      this.peaks.shift()
  }

  private severity(value: FrameSupplyAnomaly): number {
    if (Number.isFinite(value.severityMs))
      return value.severityMs!
    const t = value.times
    return Math.max(0, (t[1] ?? 0) - (t[0] ?? 0), (t[2] ?? 0) - (t[1] ?? 0), (t[3] ?? 0) - (t[2] ?? 0) - (value.offsetMs ?? 0), (t[4] ?? 0) - (t[3] ?? 0))
  }

  ackSent(sequence: number, atEpochMs: number): void {
    const sample = this.anomalies.find(value => value.sequence === sequence)
    if (sample)
      sample.times[5] = atEpochMs
    const peak = this.peaks.find(value => value.sequence === sequence)
    if (peak)
      peak.times[5] = atEpochMs
  }

  ackReceived(sequence: number, atEpochMs: number): void {
    const sample = this.anomalies.find(value => value.sequence === sequence)
    if (sample)
      sample.times[6] = atEpochMs
    const peak = this.peaks.find(value => value.sequence === sequence)
    if (peak)
      peak.times[6] = atEpochMs
  }

  snapshot(atMs = performance.now()): FrameSupplyDiagnosticsObservation {
    const copy = <T extends FrameSupplyAnomaly>(value: T) => ({ ...value, reasons: [...value.reasons], times: [...value.times], longTasks: this.tasks.filter(task => task.atMs <= value.atMs && task.atMs + task.durationMs >= value.atMs - 150).map(task => ({ ...task })) })
    return { count: this.count, suppressed: this.suppressed, taskState: this.taskState, samples: this.anomalies.map(copy), peaks: this.peaks.map(value => ({ ...copy(value), closed: value.windowEndMs <= atMs })) }
  }

  dispose(): void {
    this.observer?.disconnect()
    this.observer = undefined
    this.taskState = 'stopped'
    this.tasks.length = 0
  }
}
