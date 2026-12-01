import type { PlayerEvents } from '../../player/api/events'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { TypedEventEmitter } from '../../player/api/events'
import { observeRetiringRenderers } from './browser-client-retirement'

afterEach(() => vi.useRealTimers())

describe('retiring client renderer evidence', () => {
  it('waits for both current and pending Workers and releases its terminal subscription', async () => {
    vi.useFakeTimers()
    const events = new TypedEventEmitter<PlayerEvents>()
    const write = vi.fn()
    const unsubscribe = vi.fn()
    const stopped = vi.fn()
    const retirement = observeRetiringRenderers({
      renderers: [{ generation: 1, execution: { mode: 'worker-direct', state: 'ready' } }, { generation: 2, execution: { mode: 'window-read-worker-render', state: 'preparing' } }],
      subscribe: (listener) => {
        const dispose = events.on('media.resourcesObserved', listener)
        return () => {
          unsubscribe()
          dispose()
        }
      },
      write,
    }).then(stopped)
    const terminal = (rendererGeneration: number) => ({ reason: 'rendererExecutionStopped', resources: { rendererGeneration, gpuObjects: 0, execution: { state: 'stopped', stop: { acknowledged: true, heldFrames: 0, gpuObjects: 0 } } } })
    events.emit('media.resourcesObserved', terminal(3))
    events.emit('media.resourcesObserved', terminal(1))
    await Promise.resolve()
    expect(stopped).not.toHaveBeenCalled()
    expect(write).toHaveBeenCalledTimes(1)
    events.emit('media.resourcesObserved', terminal(2))
    await retirement
    expect(write).toHaveBeenCalledTimes(2)
    expect(unsubscribe).toHaveBeenCalledTimes(1)
    expect(vi.getTimerCount()).toBe(0)
    events.emit('media.resourcesObserved', terminal(1))
    expect(write).toHaveBeenCalledTimes(2)
  })

  it('bounds a missing stop reply and retains its incomplete observation', async () => {
    vi.useFakeTimers()
    const events = new TypedEventEmitter<PlayerEvents>()
    const write = vi.fn()
    const retirement = observeRetiringRenderers({ renderers: [{ generation: 4, execution: { mode: 'worker-direct', state: 'ready' } }], subscribe: listener => events.on('media.resourcesObserved', listener), write })
    await vi.advanceTimersByTimeAsync(1250)
    await retirement
    expect(write).toHaveBeenCalledWith('browserMediaResourcesObserved', { reason: 'rendererStopObservationTimeout', resources: { pendingRenderers: 1 } })
    expect(vi.getTimerCount()).toBe(0)
    events.emit('media.resourcesObserved', { reason: 'rendererExecutionStopped', resources: { rendererGeneration: 4 } })
    expect(write).toHaveBeenCalledTimes(1)
  })

  it('finishes immediately for main renderers and already stopped Workers', async () => {
    const subscribe = vi.fn()
    await observeRetiringRenderers({ renderers: [{ generation: 1, execution: { mode: 'main' } }, { generation: 2, execution: { mode: 'worker-direct', state: 'stopped' } }], subscribe, write: vi.fn() })
    expect(subscribe).not.toHaveBeenCalled()
  })
})
