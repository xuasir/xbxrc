import type { RuntimeLaunchSpec } from '../types'
import type { RuntimePort } from './runtime-contract'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { normalizeRenderControls } from '../../shared/config/render-controls'

const mocks = vi.hoisted(() => ({
  launch: vi.fn(async (_spec: unknown, _operation?: unknown) => {}),
  stop: vi.fn(async () => {}),
  native: vi.fn(),
}))
vi.mock('../../services/rpc', () => ({ rpc: { streaming: { decideRecovery: vi.fn() } } }))
vi.mock('../../services/runtime-trace', () => ({ recordStreamTrace: vi.fn(async () => {}) }))
vi.mock('./native-runtime', () => ({ createNativeRuntime: mocks.native }))

beforeEach(() => {
  vi.clearAllMocks()
  mocks.launch.mockResolvedValue(undefined)
  mocks.native.mockReturnValue({
    launch: mocks.launch,
    stop: mocks.stop,
    subscribe: () => () => {},
    applyDisplayState: vi.fn(),
    setAudioVolume: vi.fn(),
  } as unknown as RuntimePort)
})

function spec(): RuntimeLaunchSpec {
  return {
    sessionId: 'native-session',
    targetType: 'home',
    turnSource: 'fallback',
    runtime: {
      mode: 'rust-owned',
      microphone: 'sidecar',
      microphoneStartWithSession: false,
      turnServer: { url: 'turn:relay.example:3478', username: 'user', credential: 'credential' },
    } as RuntimeLaunchSpec['runtime'],
    render: { displayOptions: normalizeRenderControls({}).displayOptions, videoFormat: 'Contain' } as RuntimeLaunchSpec['render'],
  }
}

async function host() {
  const { useStreamRuntimeHost } = await import('./runtime-host')
  return useStreamRuntimeHost({
    playerElementId: 'native-player',
    getRenderControls: () => normalizeRenderControls({}),
    onConnectionStateChange: vi.fn(),
    onPresentationMilestoneChange: vi.fn(),
    onRuntimeError: vi.fn(),
    onRuntimePhaseChange: vi.fn(),
    onFrameReady: vi.fn(),
  })
}

describe('native runtime host', () => {
  it('passes the configured TURN server to Rust and binds native ownership', async () => {
    const runtime = await host()
    const input = spec()
    await runtime.startRuntime(input)
    expect(mocks.native).toHaveBeenCalledOnce()
    expect(mocks.launch.mock.calls[0]?.[0]).toMatchObject({ runtime: { turnServer: input.runtime.turnServer } })
    expect(runtime.activeEngine.value).toBe('native')
    expect(runtime.microphoneState.value.owner).toBe('sidecar')
    await runtime.closeRuntime('test-complete')
    expect(mocks.stop).toHaveBeenCalledOnce()
  })

  it('cleans up a failed native launch and preserves its error', async () => {
    mocks.launch.mockRejectedValueOnce(new Error('native launch failed'))
    const runtime = await host()
    await expect(runtime.startRuntime(spec())).rejects.toThrow('native launch failed')
    expect(mocks.launch).toHaveBeenCalledOnce()
    expect(mocks.stop).toHaveBeenCalledOnce()
    expect(runtime.activeEngine.value).toBeNull()
  })
})
