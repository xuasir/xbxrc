type BufferedReceiver = RTCRtpReceiver & { jitterBufferTarget: number | null }

export interface ReceiverBufferTargetResult {
  status: 'applied' | 'unsupported' | 'failed'
  targetMs?: number | null
  previousTargetMs?: number | null
}

/** 标准receiver提示只修改现有接收器，原值随接收器归属保存并在退出时恢复。 */
export class ReceiverBufferTargetController {
  private readonly originals = new Map<BufferedReceiver, number | null>()

  constructor(private readonly receivers: () => readonly RTCRtpReceiver[], private readonly kind: 'audio' | 'video' = 'audio') {}

  snapshot(trackId?: string): { supported: boolean, targetMs?: number | null, trackId?: string } {
    const receiver = this.receiver(trackId)
    if (!receiver)
      return { supported: false }
    try {
      const targetMs = receiver.jitterBufferTarget
      return { supported: targetMs === null || (Number.isFinite(targetMs) && targetMs >= 0), targetMs, trackId: receiver.track.id }
    }
    catch { return { supported: false } }
  }

  set(targetMs: number, trackId?: string): ReceiverBufferTargetResult {
    const receiver = this.receiver(trackId)
    if (!receiver || !this.snapshot(trackId).supported)
      return { status: 'unsupported' }
    if (!Number.isFinite(targetMs) || targetMs < 0 || targetMs > 4000)
      return { status: 'failed' }
    const previous = receiver.jitterBufferTarget
    try {
      this.originals.set(receiver, this.originals.has(receiver) ? this.originals.get(receiver)! : previous)
      receiver.jitterBufferTarget = targetMs
      if (receiver.jitterBufferTarget === targetMs)
        return { status: 'applied', targetMs, previousTargetMs: previous }
    }
    catch { /* 提示拒绝时恢复原值，播放生命周期继续由现有媒体栈推进。 */ }
    try {
      receiver.jitterBufferTarget = previous
      if (receiver.jitterBufferTarget === previous && previous === this.originals.get(receiver))
        this.originals.delete(receiver)
    }
    catch { /* 退出仍会对保留的原接收器重试恢复。 */ }
    return { status: 'failed' }
  }

  restore(): ReceiverBufferTargetResult {
    let status: ReceiverBufferTargetResult['status'] = 'applied'
    let targetMs: number | null | undefined
    let previousTargetMs: number | null | undefined
    const singleReceiver = this.originals.size === 1
    for (const [receiver, original] of this.originals) {
      try {
        const previous = receiver.jitterBufferTarget
        receiver.jitterBufferTarget = original
        if (receiver.jitterBufferTarget !== original)
          throw new Error('receiverBufferTargetRestoreRejected')
        if (singleReceiver) {
          targetMs = receiver.jitterBufferTarget
          previousTargetMs = previous
        }
        this.originals.delete(receiver)
      }
      catch { status = 'failed' }
    }
    return { status, targetMs, previousTargetMs }
  }

  private receiver(trackId: string | undefined): BufferedReceiver | undefined {
    try {
      const receiver = trackId ? this.receivers().find(receiver => receiver.track?.kind === this.kind && receiver.track.id === trackId && receiver.track.readyState !== 'ended') : undefined
      return receiver && 'jitterBufferTarget' in receiver ? receiver as BufferedReceiver : undefined
    }
    catch { return undefined }
  }
}
