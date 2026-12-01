import type { PlayerEvents } from '../../player/api/events'

type ResourcesObserved = PlayerEvents['media.resourcesObserved']

/** 退出只保留当前 Worker 的终端观察，回执或 deadline 后释放订阅。 */
export function observeRetiringRenderers(input: {
  renderers: ReadonlyArray<{ generation: number, execution?: { mode?: string, state?: string } }>
  subscribe: (listener: (payload: ResourcesObserved) => void) => () => void
  write: (event: string, payload: Record<string, unknown>) => void
}): Promise<void> {
  const pending = new Set(input.renderers
    .filter(renderer => renderer.execution?.mode && renderer.execution.mode !== 'main' && renderer.execution.state !== 'stopped')
    .map(renderer => renderer.generation))
  if (pending.size === 0)
    return Promise.resolve()

  return new Promise<void>((resolve) => {
    let finished = false
    let timer: ReturnType<typeof setTimeout> | undefined
    let unsubscribe: (() => void) | undefined
    const finish = () => {
      if (finished)
        return
      finished = true
      clearTimeout(timer)
      unsubscribe?.()
      resolve()
    }
    unsubscribe = input.subscribe((payload) => {
      const generation = payload.resources.rendererGeneration
      if (finished || payload.reason !== 'rendererExecutionStopped' || typeof generation !== 'number' || !pending.delete(generation))
        return
      try {
        input.write('renderExecutionStopped', payload.resources)
      }
      finally {
        if (pending.size === 0)
          finish()
      }
    })
    // Worker 的最外层停止 deadline 为 1000ms，保留终端消息交付余量。
    timer = setTimeout(() => {
      try {
        input.write('browserMediaResourcesObserved', { reason: 'rendererStopObservationTimeout', resources: { pendingRenderers: pending.size } })
      }
      finally {
        finish()
      }
    }, 1250)
  })
}
