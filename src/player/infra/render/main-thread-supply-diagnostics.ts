import type { FrameSupplyAnomaly, FrameSupplyDiagnosticsObservation, MainThreadSupplyObservation } from '../../domain/media'

interface Dispatch {
  sourceEpochMs: number
  receivedEpochMs: number
  uncertaintyMs: number
}

/** 复用100ms快照观察Main派发；固定64个交接和16个任务，低频关联Reader范围。 */
export class MainThreadSupplyDiagnostics {
  private readonly dispatches: Dispatch[] = []
  private readonly tasks: Array<{ atMs: number, durationMs: number }> = []
  private observer?: PerformanceObserver
  private taskState: MainThreadSupplyObservation['taskState'] = 'unavailable'
  private startedAtEpochMs = performance.timeOrigin + performance.now()

  constructor() {
    try {
      if (typeof PerformanceObserver === 'function' && PerformanceObserver.supportedEntryTypes?.includes('longtask')) {
        this.observer = new PerformanceObserver((list) => {
          if (this.taskState === 'stopped')
            return
          for (const entry of list.getEntries()) {
            const atMs = performance.timeOrigin + entry.startTime
            if (!Number.isFinite(atMs) || !Number.isFinite(entry.duration) || entry.duration < 0 || atMs < this.startedAtEpochMs)
              continue
            this.tasks.push({ atMs, durationMs: entry.duration })
            if (this.tasks.length > 16)
              this.tasks.shift()
          }
        })
        this.observer.observe({ type: 'longtask' })
        this.taskState = 'observing'
      }
    }
    catch {
      this.observer?.disconnect()
      this.observer = undefined
      this.taskState = 'failed'
    }
  }

  reset(atEpochMs: number): void {
    this.dispatches.length = this.tasks.length = 0
    this.startedAtEpochMs = atEpochMs
  }

  record(source: { atMs: number, uncertaintyMs: number } | undefined, receivedEpochMs: number): void {
    if (this.taskState === 'stopped' || !source || receivedEpochMs < source.atMs - source.uncertaintyMs)
      return
    this.dispatches.push({ sourceEpochMs: source.atMs, receivedEpochMs, uncertaintyMs: source.uncertaintyMs })
    if (this.dispatches.length > 64)
      this.dispatches.shift()
  }

  private correlate(value: FrameSupplyAnomaly, mainReader: boolean, epoch: number): MainThreadSupplyObservation {
    const [start, end] = value.times
    const qualified = mainReader && Number.isFinite(start) && Number.isFinite(end) && end! >= start!
    const dispatches = qualified ? this.dispatches.filter(d => d.receivedEpochMs + d.uncertaintyMs >= start! && d.sourceEpochMs - d.uncertaintyMs <= end!) : []
    const tasks = qualified ? this.tasks.filter(t => t.atMs <= end! && t.atMs + t.durationMs >= start!) : []
    return {
      readerScope: mainReader ? 'main-thread' : 'worker',
      observedAtEpochMs: epoch,
      taskState: this.taskState,
      dispatchSamples: dispatches.length,
      dispatchSpanMs: dispatches.length ? Math.max(...dispatches.map(d => d.receivedEpochMs)) - Math.min(...dispatches.map(d => d.sourceEpochMs)) : undefined,
      dispatchMaxMs: dispatches.length ? Math.max(0, ...dispatches.map(d => d.receivedEpochMs - d.sourceEpochMs)) : undefined,
      dispatchLowerBoundMs: dispatches.length ? Math.max(0, ...dispatches.map(d => d.receivedEpochMs - d.sourceEpochMs - d.uncertaintyMs)) : undefined,
      uncertaintyMs: dispatches.length ? Math.max(...dispatches.map(d => d.uncertaintyMs)) : undefined,
      longTaskCount: tasks.length,
      longTaskOverlapMs: tasks.reduce((sum, t) => sum + Math.max(0, Math.min(end!, t.atMs + t.durationMs) - Math.max(start!, t.atMs)), 0),
      longTasks: tasks.slice(-2).map(t => ({ ...t })),
    }
  }

  decorate(value: FrameSupplyDiagnosticsObservation, mainReader: boolean, epoch: number): FrameSupplyDiagnosticsObservation {
    const copy = <T extends FrameSupplyAnomaly>(sample: T) => ({ ...sample, mainThread: this.correlate(sample, mainReader, epoch) })
    return { ...value, samples: value.samples.map(copy), peaks: value.peaks?.map(copy) }
  }

  dispose(): void {
    this.observer?.disconnect()
    this.observer = undefined
    this.taskState = 'stopped'
  }
}
