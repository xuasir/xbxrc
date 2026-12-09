/** 常规预算直接追逐最新候选，显式低帧率预算使用滚动准入时间。 */
export class FramePacer {
  private nextAllowedAtMs?: number
  private targetFps = 60
  private previousCandidateAtMs?: number
  private burstCredit = 2
  lastDropReason?: 'rateLimited' | 'burst'

  reset(): void {
    this.nextAllowedAtMs = this.previousCandidateAtMs = undefined
    this.burstCredit = 2
    this.lastDropReason = undefined
  }

  setTargetFps(fps: number): void {
    const next = Number.isFinite(fps) ? Math.max(0, fps) : 60
    if (next !== this.targetFps) {
      this.targetFps = next
      this.nextAllowedAtMs = undefined
      this.previousCandidateAtMs = undefined
      this.burstCredit = 2
    }
  }

  admit(atMs: number): boolean {
    this.lastDropReason = undefined
    if (this.targetFps <= 0 || !Number.isFinite(atMs))
      return false
    if (this.targetFps >= 60) {
      const intervalMs = 1000 / this.targetFps
      const gapMs = this.previousCandidateAtMs === undefined ? intervalMs : atMs - this.previousCandidateAtMs
      this.previousCandidateAtMs = atMs
      // 正常相位即时提交；恢复微突发最多预借两帧，后续按源预算回补。
      this.burstCredit = gapMs < 0 || gapMs >= intervalMs / 4 ? 2 : Math.min(2, this.burstCredit + gapMs / intervalMs)
      if (this.burstCredit + 1e-6 < 1) {
        this.lastDropReason = 'burst'
        return false
      }
      this.burstCredit--
      return true
    }
    const intervalMs = 1000 / this.targetFps
    const nextAtMs = this.nextAllowedAtMs ?? atMs
    if (atMs + 1 < nextAtMs) {
      this.lastDropReason = 'rateLimited'
      return false
    }
    // 保留周期内剩余额度以均匀限流，长间隔后只给当前候选一次新额度。
    this.nextAllowedAtMs = (atMs - nextAtMs >= intervalMs ? atMs : nextAtMs) + intervalMs
    return true
  }
}
