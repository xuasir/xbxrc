import { describe, expect, it, vi } from 'vitest'
import { useStreamPageOperations } from './stream-page-operations'

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (error: unknown) => void
  const promise = new Promise<T>((yes, no) => {
    resolve = yes
    reject = no
  })
  return { promise, resolve, reject }
}
describe('stream page operation feedback', () => {
  it('keeps one operation in flight and reports rejected actions without exposing errors', async () => {
    const request = deferred<boolean>()
    const perform = vi.fn(() => request.promise)
    const actions = useStreamPageOperations(key => key)
    const first = actions.run('text', perform)
    await actions.run('text', perform)
    expect(perform).toHaveBeenCalledTimes(1)
    expect(actions.pending.text).toBe(true)
    request.resolve(false)
    expect(await first).toBe(false)
    expect(actions.errors.text).toBe('streamPage.operations.text')
    expect(actions.pending.text).toBe(false)
    expect(await actions.run('text', async () => true)).toBe(true)
    expect(actions.errors.text).toBeUndefined()
  })

  it('invalidates a closed panel and absorbs old completions while a new operation runs', async () => {
    const old = deferred<void>()
    const current = deferred<void>()
    const actions = useStreamPageOperations(key => key)
    const oldSuccess = vi.fn()
    const first = actions.run('display', () => old.promise, oldSuccess)
    actions.invalidate('display')
    const second = actions.run('display', () => current.promise)
    old.reject(new Error('private-account'))
    await first
    expect(actions.errors.display).toBeUndefined()
    expect(actions.pending.display).toBe(true)
    expect(oldSuccess).toHaveBeenCalledTimes(0)
    current.resolve()
    await second
    expect(actions.pending.display).toBe(false)
  })

  it('revokes continuation eligibility and separates navigation failure from shutdown failure', async () => {
    const waiting = deferred<void>()
    const actions = useStreamPageOperations(key => key)
    let current!: () => boolean
    const run = actions.run('export', async (isCurrent) => {
      current = isCurrent
      await waiting.promise
    })
    expect(current()).toBe(true)
    actions.invalidate('export')
    expect(current()).toBe(false)
    waiting.resolve()
    expect(await run).toBe(false)
    await actions.run('powerOff', async () => {
      throw new Error('streamNavigationFailed')
    })
    expect(actions.errorCodes.powerOff).toBe('navigationFailed')
    expect(actions.errors.powerOff).toBe('streamPage.operations.exit')
    await actions.run('powerOff', async () => {
      throw new Error('powerOffRejected')
    })
    expect(actions.errorCodes.powerOff).toBeUndefined()
    expect(actions.errors.powerOff).toBe('streamPage.operations.powerOff')
  })

  it('records operationCompleted instead of cancelled when a leave-page operation unmounts cleanly', async () => {
    const { inputUiTrace } = await import('../navigation/core/input-trace')
    const recorded: Array<Record<string, unknown>> = []
    const detach = inputUiTrace.attach({
      enabled: () => true,
      write: (_event, payload) => {
        recorded.push(payload)
        return true
      },
      anomaly: () => {},
      input: () => ({ owner: 'ui', backend: 'browser', activeDeviceId: null, exclusiveCapture: false }),
    })
    try {
      const actions = useStreamPageOperations(key => key)
      const onSuccess = vi.fn()
      const leaving = actions.run('powerOff', async () => {
        actions.invalidate(undefined, 'unmount')
      }, onSuccess, { completeOnUnmount: true })
      expect(await leaving).toBe(true)
      expect(onSuccess).not.toHaveBeenCalled()
      expect(recorded.at(-1)).toMatchObject({ action: 'powerOff', outcome: 'operationCompleted' })

      const cancelled = actions.run('display', async () => {
        actions.invalidate(undefined, 'unmount')
      })
      expect(await cancelled).toBe(false)
      expect(recorded.at(-1)).toMatchObject({ action: 'display', outcome: 'cancelled', reason: 'cancelled' })
    }
    finally {
      detach()
    }
  })
})
