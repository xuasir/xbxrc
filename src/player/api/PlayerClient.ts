import type { LogicalButtonDto } from '@shared/gamepad/contract'
import type { InputDriverLike } from '../app/input/InputService'
import type { PlayerClientOptions } from '../domain/config'
import type { GamepadFrame, InputRuntimeConfig } from '../domain/input'
import type { AudioRuntimeConfig, MediaDiagnosticsOptions, RendererAttachSpec, RendererRuntimeConfig, StreamStats } from '../domain/media'
import type {
  ConnectParams,
  ControlChannelHealthSnapshot,
  CreateOfferOptions,
  IceCandidateLike,
  KeyframeRequestResult,
  SessionState,
  TransportRuntimeConfig,
  VideoSenderPolicyInput,
  VideoSenderPolicyResult,
} from '../domain/session'
import type { PlayerEvents } from './events'
import { InputService } from '../app/input/InputService'
import { MediaService } from '../app/media/MediaService'
import { SessionService } from '../app/session/SessionService'
import { StatsService } from '../app/stats/StatsService'
import { DEFAULT_PLAYER_OPTIONS } from '../domain/config'
import { deriveRendererAttachSpec } from '../domain/media'
import { GamepadDriver } from '../infra/input/GamepadDriver'
import { TypedEventEmitter } from './events'

type PlayerInputDriver = InputDriverLike & {
  setApplication?: (app: PlayerClient) => void
}

export interface PlayerClientInit extends Omit<
  Partial<PlayerClientOptions>,
  'input' | 'audio' | 'renderer' | 'transport'
> {
  input?: Partial<InputRuntimeConfig>
  audio?: Partial<AudioRuntimeConfig>
  renderer?: Partial<RendererRuntimeConfig>
  transport?: Partial<TransportRuntimeConfig>
}

export interface PlayerInputController {
  updateConfig: (config: Partial<InputRuntimeConfig>) => void
  setGamepadState: (state: GamepadFrame) => void
  pressButton: (button: LogicalButtonDto, durationMs: number) => void
  pressButtonStart: (button: LogicalButtonDto) => void
  pressButtonEnd: (button: LogicalButtonDto) => void
  moveLeftStick: (x: number, y: number) => void
  moveRightStick: (x: number, y: number) => void
}

export interface PlayerAudioController {
  updateConfig: (config: Partial<AudioRuntimeConfig>) => void
  setVolumeDirect: (value: number) => void
  startMic: () => Promise<void>
  stopMic: () => Promise<void>
  getMicState: () => { capturing: boolean, paused: boolean }
}

export interface PlayerStatsController {
  snapshot: () => Promise<StreamStats>
  subscribe: (listener: (stats: StreamStats) => void) => () => void
}

export class PlayerClient {
  private readonly emitter = new TypedEventEmitter<PlayerEvents>()
  private readonly gamepadDriver: InputDriverLike
  private readonly inputService: InputService
  private readonly mediaService: MediaService
  private readonly sessionService: SessionService
  private readonly statsService: StatsService
  private options: PlayerClientOptions
  private readonly captures = new Set<AbortController>()
  private readonly buttonReleases = new Map<LogicalButtonDto, number>()

  constructor(options: PlayerClientInit) {
    const defaults = DEFAULT_PLAYER_OPTIONS()
    this.options = {
      ...defaults,
      ...options,
      input: { ...defaults.input, ...(options.input ?? {}) },
      audio: { ...defaults.audio, ...(options.audio ?? {}) },
      renderer: { ...defaults.renderer, ...(options.renderer ?? {}) },
      transport: { ...defaults.transport, ...(options.transport ?? {}) },
      uiSystem: options.uiSystem ?? defaults.uiSystem,
      uiVersion: options.uiVersion ?? defaults.uiVersion,
    }
    const nextInputDriver = this.resolveInputDriverOption(options.inputDriver)
    this.options.audio.requestedChannelCount = this.options.transport.forceMonoAudio ? 1 : 2
    this.gamepadDriver = this.createInputDriver(nextInputDriver)
    this.inputService = new InputService(this.gamepadDriver, this.emitter, this.options.input)
    if (nextInputDriver && typeof nextInputDriver.setApplication === 'function') {
      nextInputDriver.setApplication(this)
    }
    this.mediaService = new MediaService(
      () => this.resolveContainer(),
      this.options.audio,
      this.options.renderer,
      deriveRendererAttachSpec(this.options.renderer),
      this.inputService,
      this.emitter,
    )
    this.sessionService = new SessionService(
      this.options,
      this.inputService,
      this.mediaService,
      this.emitter,
    )
    this.statsService = new StatsService(() => this.sessionService.getPeer(), this.emitter, () => this.mediaService.snapshotRendererObservation(), () => this.mediaService.snapshotAudioObservation())
    this.statsService.start()
  }

  events(): TypedEventEmitter<PlayerEvents> {
    return this.emitter
  }

  getState(): SessionState {
    return this.sessionService.getState()
  }

  bind(params?: ConnectParams): void {
    this.sessionService.bind(params?.turnServer)
    void this.statsService.sampleNow()
  }

  async createOffer(options?: CreateOfferOptions): Promise<RTCSessionDescriptionInit> {
    const offer = await this.sessionService.createOffer(options)
    return offer
  }

  async setRemoteDescription(answerSdp: string): Promise<void> {
    await this.sessionService.setRemoteAnswer(answerSdp)
  }

  async addIceCandidates(candidates: Array<IceCandidateLike>): Promise<void> {
    await this.sessionService.addIceCandidates(candidates)
  }

  getIceCandidates(): Array<IceCandidateLike> {
    return this.sessionService.getIceCandidates()
  }

  getPeer(): RTCPeerConnection | undefined {
    return this.sessionService.getPeer()
  }

  snapshotAudioBufferTarget() { return this.sessionService.snapshotAudioBufferTarget() }
  snapshotVideoBufferTarget() { return this.sessionService.snapshotVideoBufferTarget() }
  applyAudioBufferTarget(kind: 'reduce' | 'restore', targetMs = 40) { return this.sessionService.applyAudioBufferTarget(kind, targetMs) }

  async waitForIceCandidates(timeoutMs = 4000): Promise<Array<IceCandidateLike>> {
    const peer = this.sessionService.getPeer()
    if (!peer || peer.iceGatheringState === 'complete') {
      return this.getIceCandidates()
    }
    const resolvedPeer: RTCPeerConnection = peer

    return await new Promise<Array<IceCandidateLike>>((resolve) => {
      let settled = false
      let quietTimerId: number | null = null
      let timeoutId = 0

      const clearQuietTimer = (): void => {
        if (quietTimerId !== null) {
          window.clearTimeout(quietTimerId)
          quietTimerId = null
        }
      }

      const getIceCandidates = () => this.getIceCandidates()

      function finish(): void {
        if (settled) {
          return
        }
        settled = true
        clearQuietTimer()
        window.clearTimeout(timeoutId)
        resolvedPeer.removeEventListener('icecandidate', handleIceCandidate)
        resolvedPeer.removeEventListener('icegatheringstatechange', handleGatheringStateChange)
        resolve(getIceCandidates())
      }

      function scheduleQuietFinish(): void {
        if (getIceCandidates().length === 0) {
          return
        }
        clearQuietTimer()
        // 收到首批候选后只等一个短静默窗口，避免仍然被固定 4s gather timeout 拖慢。
        quietTimerId = window.setTimeout(finish, 150)
      }

      function handleIceCandidate(event: RTCPeerConnectionIceEvent): void {
        if (event.candidate === null) {
          finish()
          return
        }
        scheduleQuietFinish()
      }

      function handleGatheringStateChange(): void {
        if (resolvedPeer.iceGatheringState === 'complete') {
          finish()
        }
      }

      timeoutId = window.setTimeout(finish, timeoutMs)
      resolvedPeer.addEventListener('icecandidate', handleIceCandidate)
      resolvedPeer.addEventListener('icegatheringstatechange', handleGatheringStateChange)
      scheduleQuietFinish()
    })
  }

  getResolutionFeedbackState() {
    return this.inputService.getResolutionFeedbackState()
  }

  updateInputConfig(config: Partial<InputRuntimeConfig>): void {
    this.options.input = { ...this.options.input, ...config }
    this.inputService.updateConfig(config)
  }

  updateAudioConfig(config: Partial<AudioRuntimeConfig>): void {
    this.options.audio = { ...this.options.audio, ...config }
    this.mediaService.updateAudioConfig(config)
  }

  updateTransportConfig(config: Partial<TransportRuntimeConfig>): void {
    this.options.transport = { ...this.options.transport, ...config }
    if (config.forceMonoAudio !== undefined)
      this.updateAudioConfig({ requestedChannelCount: config.forceMonoAudio ? 1 : 2 })
  }

  getTransportConfig(): TransportRuntimeConfig {
    return { ...this.options.transport }
  }

  hasLocalVideoSender(): boolean {
    return this.sessionService.hasLocalVideoSender()
  }

  getRemoteVideoBitrateCapKbps(): number | undefined {
    return this.sessionService.getRemoteVideoBitrateCapKbps()
  }

  rollbackMediaNegotiation(): Promise<void> {
    return this.sessionService.rollbackMediaNegotiation()
  }

  async applyVideoBitrateSoftCapKbps(maxBitrateKbps: number): Promise<VideoSenderPolicyResult> {
    return await this.sessionService.applyVideoBitrateSoftCapKbps(maxBitrateKbps)
  }

  async applyVideoSenderPolicy(input: VideoSenderPolicyInput): Promise<VideoSenderPolicyResult> {
    return await this.sessionService.applyVideoSenderPolicy(input)
  }

  requestVideoKeyframe(): KeyframeRequestResult {
    return this.sessionService.requestVideoKeyframe()
  }

  /** 重建播放元素；恢复效果由当前代际的新帧事实确认。 */
  rebuildVideoPlayback(): boolean {
    return this.mediaService.rebuildVideoPlayback()
  }

  getControlChannelHealthSnapshot(): ControlChannelHealthSnapshot {
    return this.sessionService.getControlChannelHealthSnapshot()
  }

  updateRenderer(config: Partial<RendererRuntimeConfig>): void {
    this.options.renderer = { ...this.options.renderer, ...config }
    this.mediaService.updateRendererConfig(config)
  }

  updateRendererAttach(spec: RendererAttachSpec): void {
    this.mediaService.updateRendererAttach(spec)
  }

  retryRendering(): void { this.mediaService.retryRendering() }

  updateRendererState(
    config: Partial<RendererRuntimeConfig>,
    spec: RendererAttachSpec,
  ): void {
    this.options.renderer = { ...this.options.renderer, ...config }
    this.mediaService.updateRendererState(config, spec)
  }

  async startMic(): Promise<void> {
    await this.sessionService.getChatChannel()?.startMic()
  }

  async stopMic(): Promise<void> {
    this.sessionService.getChatChannel()?.stopMic()
  }

  snapshotStats(): Promise<StreamStats> {
    return this.statsService.snapshot()
  }

  subscribeStats(listener: (stats: StreamStats) => void): () => void {
    return this.emitter.on('stats.updated', listener)
  }

  close(): void {
    this.cancelPendingUserActions()
    this.statsService.dispose()
    this.sessionService.close()
  }

  snapshotMediaResources() {
    return { ...this.mediaService.snapshotResources(), captureRequests: this.captures.size, buttonReleaseTimers: this.buttonReleases.size }
  }

  snapshotMediaDiagnostics(options?: MediaDiagnosticsOptions) {
    return this.mediaService.snapshotDiagnostics(options)
  }

  reset(): void {
    this.cancelPendingUserActions()
    this.statsService.stop()
    this.sessionService.close()
    this.statsService.start()
  }

  setGamepadState(state: GamepadFrame): void {
    this.inputService.setGamepadState(state)
  }

  pressButton(button: LogicalButtonDto, durationMs: number): void {
    this.pressButtonStart(button)
    const id = window.setTimeout(() => {
      this.buttonReleases.delete(button)
      this.pressButtonEnd(button)
    }, durationMs)
    this.buttonReleases.set(button, id)
  }

  pressButtonStart(button: LogicalButtonDto): void {
    this.cancelButtonRelease(button)
    this.inputService.pressButtonStart(button)
  }

  pressButtonEnd(button: LogicalButtonDto): void {
    this.cancelButtonRelease(button)
    this.inputService.pressButtonEnd(button)
  }

  moveLeftStick(x: number, y: number): void {
    this.inputService.moveLeftStick(x, y)
  }

  moveRightStick(x: number, y: number): void {
    this.inputService.moveRightStick(x, y)
  }

  setAudioVolumeDirect(value: number): void {
    this.mediaService.setVolumeDirect(value)
  }

  async captureRenderedFrame(timeoutMs = 3500): Promise<HTMLCanvasElement | null> {
    const controller = new AbortController()
    this.captures.add(controller)
    const timer = window.setTimeout(() => controller.abort(), Math.max(0, timeoutMs))
    try {
      return await this.mediaService.captureRenderedFrame(controller.signal)
    }
    finally {
      window.clearTimeout(timer)
      this.captures.delete(controller)
    }
  }

  private cancelButtonRelease(button: LogicalButtonDto): void {
    window.clearTimeout(this.buttonReleases.get(button))
    this.buttonReleases.delete(button)
  }

  private cancelPendingUserActions(): void {
    for (const controller of this.captures) controller.abort()
    this.captures.clear()
    for (const [button, timer] of this.buttonReleases) {
      window.clearTimeout(timer)
      this.inputService.pressButtonEnd(button)
    }
    this.buttonReleases.clear()
  }

  getMicState(): { capturing: boolean, paused: boolean } {
    return this.mediaService.getMicState()
  }

  input(): PlayerInputController {
    return {
      updateConfig: config => this.updateInputConfig(config),
      setGamepadState: state => this.setGamepadState(state),
      pressButton: (button, durationMs) => this.pressButton(button, durationMs),
      pressButtonStart: button => this.pressButtonStart(button),
      pressButtonEnd: button => this.pressButtonEnd(button),
      moveLeftStick: (x, y) => this.moveLeftStick(x, y),
      moveRightStick: (x, y) => this.moveRightStick(x, y),
    }
  }

  audio(): PlayerAudioController {
    return {
      updateConfig: config => this.updateAudioConfig(config),
      setVolumeDirect: value => this.setAudioVolumeDirect(value),
      startMic: () => this.startMic(),
      stopMic: () => this.stopMic(),
      getMicState: () => this.getMicState(),
    }
  }

  stats(): PlayerStatsController {
    return {
      snapshot: () => this.snapshotStats(),
      subscribe: listener => this.subscribeStats(listener),
    }
  }

  private resolveContainer(): HTMLElement {
    if (typeof this.options.container === 'string') {
      const element = document.getElementById(this.options.container)
      if (!element) {
        throw new Error(`Container not found: ${this.options.container}`)
      }
      return element
    }
    return this.options.container
  }

  private createInputDriver(inputDriver?: PlayerInputDriver | null): InputDriverLike {
    if (inputDriver === null) {
      return {
        start: () => undefined,
        stop: () => undefined,
        requestStates: () => [],
      }
    }
    if (inputDriver !== undefined) {
      return inputDriver
    }
    return new GamepadDriver({
      onGamepadAdded: index => this.sessionService.getControlChannel()?.sendGamepadAdded(index),
      onGamepadRemoved: index =>
        this.sessionService.getControlChannel()?.sendGamepadRemoved(index),
      onFrame: frame => this.inputService.queueGamepadState(frame),
    })
  }

  private resolveInputDriverOption(inputDriver: unknown): PlayerInputDriver | null | undefined {
    if (inputDriver === null) {
      return null
    }

    return inputDriver !== undefined ? (inputDriver as PlayerInputDriver) : undefined
  }
}
