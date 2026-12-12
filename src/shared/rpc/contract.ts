import type { RuntimeFeatureCapabilities } from '../config/runtime-features'
import type { RumbleResult } from '../gamepad/backend'
import type { GamepadRumbleEffectDto, LogicalPadStateDto } from '../gamepad/contract'
import type { NativeInputSnapshotDto } from '../gamepad/native-backend'
import type { CloudCatalog, CloudCatalogStatus, CloudDetail, CloudPreferences, CloudTitle, CloudTitleSummary, CloudWait } from './cloud'
import type { HostsSnapshot, HostSummary } from './hosts'
import type { ConsoleLibrary, LibraryAchievement, LibraryGame, LibraryMedia, LibraryPage, LocalLibraryMedia, MediaKind, PersonalAccount, Playtime, QueryResult } from './library'
import type {
  NativeRtcCapabilitiesResult,
  NativeRtcCloseParams,
  NativeRtcCloseResult,
  NativeRtcSnapshotResult,
  NativeRtcStartParams,
  NativeRtcStartResult,
  NativeRtcUpdateControlsParams,
} from './nativeRtc'
import type { PlayPreferences, PlayPreferencesPatch } from './play'
import type {
  DiagnosticCapture,
  DiagnosticSaveParams,
  DiagnosticSaveResult,
  RuntimeTraceAckResult,
  RuntimeTraceExport,
  RuntimeTraceFlushResult,
  RuntimeTraceProducerPolicy,
  RuntimeTraceRecordBatchParams,
  RuntimeTraceRecordBatchResult,
  RuntimeTraceRecordEventParams,
  RuntimeTraceStatus,
} from './runtimeTrace'
import type {
  StreamingCancelStartupParams,
  StreamingCancelStartupResult,
  StreamingCloseSessionParams,
  StreamingCloseSessionResult,
  StreamingDecideRecoveryParams,
  StreamingDecideRecoveryResult,
  StreamingExchangeOfferParams,
  StreamingExchangeOfferResult,
  StreamingGetSessionProgressParams,
  StreamingListActiveSessionsParams,
  StreamingListActiveSessionsResult,
  StreamingPollIceParams,
  StreamingPollIceResult,
  StreamingSessionProgressSnapshot,
  StreamingStartSessionParams,
  StreamingStartSessionResult,
  StreamingSubmitIceParams,
  StreamingSubmitIceResult,
} from './streaming'
import type { RpcMethod } from './types'

type RpcConfigGroup = Record<string, unknown>

export interface XBoxRpcSchema {
  app: {
    getVersion: RpcMethod<void, string>
    ping: RpcMethod<{ message: string }, { message: string, at: string }>
    isFullscreen: RpcMethod<void, boolean>
    toggleFullscreen: RpcMethod<void, boolean>
    enterFullscreen: RpcMethod<void, boolean>
    exitFullscreen: RpcMethod<void, boolean>
    getStartupFlags: RpcMethod<void, { fullscreen: boolean, autoConnect: string }>
    resetAutoConnect: RpcMethod<void, { reset: boolean }>
    clearUserData: RpcMethod<void, { cleared: boolean }>
    clearData: RpcMethod<
      void,
      { cleared: boolean, legacyStateCleared: boolean, restarted: boolean }
    >
    saveBinaryFile: RpcMethod<
      {
        suggestedName: string
        dataBase64: string
      },
      { saved: boolean, canceled: boolean, path: string | null }
    >
    quit: RpcMethod<void, { accepted: boolean }>
    restart: RpcMethod<void, { accepted: boolean }>
  }
  auth: {
    getState: RpcMethod<
      void,
      {
        provider: 'xal' | 'msal'
        isAuthenticating: boolean
        isAuthenticated: boolean
        appLevel: number
      }
    >
    checkAuthentication: RpcMethod<void, { provider: 'xal' | 'msal', startedSilentFlow: boolean }>
    login: RpcMethod<
      void,
      {
        provider: 'xal' | 'msal'
        mode: 'oauth-window' | 'device-code'
        oauth?: { url: string, state: string }
        deviceCode?: {
          userCode: string
          deviceCode: string
          verificationUri: string
          message: string
          expiresIn: number
          interval: number
        }
      }
    >
    clearAuthCache: RpcMethod<
      { scope: 'ephemeral' | 'all' },
      { cleared: boolean, scope: 'ephemeral' | 'all' }
    >
    logout: RpcMethod<void, { loggedOut: boolean }>
  }
  config: {
    getRuntimeFeatures: RpcMethod<void, RuntimeFeatureCapabilities>
    get: RpcMethod<{ keys: string[] }, unknown>
    set: RpcMethod<{ patch: Record<string, unknown> }, unknown>
    getGroups: RpcMethod<
      void,
      {
        app: RpcConfigGroup
        streaming: RpcConfigGroup
        host: RpcConfigGroup
        xcloud: RpcConfigGroup
        input: RpcConfigGroup
      }
    >
  }
  data: {
    getPlayPreferences: RpcMethod<void, [string, PlayPreferences]>
    updatePlayPreferences: RpcMethod<{ scopeKey: string, patch: PlayPreferencesPatch }, PlayPreferences>
    getLibraryGame: RpcMethod<{ targetXuid?: string, xboxTitleId: string }, QueryResult<LibraryGame | null>>
    getPersonalAccount: RpcMethod<{ targetXuid?: string }, QueryResult<PersonalAccount>>
    getGameHistory: RpcMethod<{ targetXuid?: string, continuation?: string }, QueryResult<LibraryPage<LibraryGame>>>
    getAchievements: RpcMethod<{ targetXuid?: string, xboxTitleId: string, continuation?: string, language: string }, QueryResult<LibraryPage<LibraryAchievement>>>
    getPlaytimes: RpcMethod<{ targetXuid?: string, xboxTitleIds: string[] }, QueryResult<Playtime[]>>
    getConsoleLibrary: RpcMethod<{ consoleId: string }, QueryResult<ConsoleLibrary>>
    getMedia: RpcMethod<{ kind: MediaKind, continuation?: string }, QueryResult<LibraryPage<LibraryMedia>>>
    resolveMedia: RpcMethod<{ kind: MediaKind, id: string, continuation?: string }, QueryResult<LibraryMedia>>
    saveMedia: RpcMethod<{ kind: MediaKind, id: string, continuation?: string }, { saved: boolean, canceled: boolean }>
    getLocalMedia: RpcMethod<void, LocalLibraryMedia[]>
    saveStreamScreenshot: RpcMethod<{ pngBase64: string, titleName: string, xboxTitleId?: string }, LocalLibraryMedia>
    downloadMedia: RpcMethod<{ kind: MediaKind, id: string, continuation?: string }, LocalLibraryMedia>
    exportLocalMedia: RpcMethod<{ id: string }, { saved: boolean, canceled: boolean }>
    shareMedia: RpcMethod<{ kind: MediaKind, id: string, local: boolean, continuation?: string }, { opened: boolean }>
    openLocalMediaDirectory: RpcMethod<void, { opened: boolean }>

    getUserProfile: RpcMethod<
      void,
      {
        signedIn: boolean
        gameDisplayName: string
        gameDisplayPicRaw: string
        gamertag: string
        gamerscore: string
        settings: Record<string, string>
        appLevel: number
      }
    >
    getHosts: RpcMethod<void, HostSummary[]>
    getHostsSnapshot: RpcMethod<void, HostsSnapshot>
    refreshHosts: RpcMethod<void, HostsSnapshot>
    getRemoteConsoles: RpcMethod<
      void,
      Array<{
        id?: string
        deviceId?: string
        serverId?: string
        name?: string
        deviceName?: string
        locale?: string
        region?: string
        powerState?: string
        consoleType?: string
        remoteManagementEnabled?: boolean
        consoleStreamingEnabled?: boolean
        digitalAssistantRemoteControlEnabled?: boolean
        wirelessWarning?: boolean
        outOfHomeWarning?: boolean
      }>
    >
    getStreamingRegions: RpcMethod<{ targetType: 'cloud' | 'home' }, { regions: Array<{ name: string, displayName: string | null, shortName: string | null, continent: string | null, isDefault: boolean }>, updatedAt: number, preferredRegionName: string }>
    getStreamingTitleInputConfig: RpcMethod<
      { xboxTitleId: string },
      { xboxTitleId: string, config: Record<string, unknown> }
    >
    powerOnConsole: RpcMethod<{ consoleId: string }, { consoleId: string, accepted: boolean }>
    powerOffConsole: RpcMethod<{ consoleId: string }, { consoleId: string, accepted: boolean }>
    sendTextToConsole: RpcMethod<
      { consoleId: string, text: string },
      { consoleId: string, accepted: boolean }
    >
    getXcloudTitles: RpcMethod<void, CloudCatalog>
    getCloudCatalogStatus: RpcMethod<void, CloudCatalogStatus>
    getCloudTitleSummary: RpcMethod<{ productId: string }, CloudTitleSummary>
    prioritizeCloudTitles: RpcMethod<{ productIds: string[] }, boolean>
    refreshXcloudTitles: RpcMethod<void, CloudCatalog>
    getCloudDetail: RpcMethod<{ productId: string }, CloudDetail>
    getCloudPreferences: RpcMethod<void, [string, CloudPreferences]>
    setCloudPreferences: RpcMethod<{ scopeKey: string, preferences: CloudPreferences }, CloudPreferences>
    resolveCloudTitle: RpcMethod<{ productId: string }, CloudTitle>
    getCloudWait: RpcMethod<{ productId: string, requestId: string }, CloudWait>
    cancelCloudWait: RpcMethod<{ requestId: string }, boolean>
    primeXcloudTitles: RpcMethod<void, boolean>
  }
  streaming: {
    startSession: RpcMethod<StreamingStartSessionParams, StreamingStartSessionResult>
    cancelStartup: RpcMethod<StreamingCancelStartupParams, StreamingCancelStartupResult>
    getSessionProgress: RpcMethod<
      StreamingGetSessionProgressParams,
      StreamingSessionProgressSnapshot | null
    >
    closeSession: RpcMethod<StreamingCloseSessionParams, StreamingCloseSessionResult>
    exchangeOffer: RpcMethod<StreamingExchangeOfferParams, StreamingExchangeOfferResult>
    submitIce: RpcMethod<StreamingSubmitIceParams, StreamingSubmitIceResult>
    pollIce: RpcMethod<StreamingPollIceParams, StreamingPollIceResult>
    listActiveSessions: RpcMethod<
      StreamingListActiveSessionsParams,
      StreamingListActiveSessionsResult
    >
    decideRecovery: RpcMethod<StreamingDecideRecoveryParams, StreamingDecideRecoveryResult>
  }
  runtimeTrace: {
    startCapture: RpcMethod<void, DiagnosticCapture>
    stopCapture: RpcMethod<{ captureId: string }, DiagnosticCapture | null>
    saveBundle: RpcMethod<DiagnosticSaveParams, DiagnosticSaveResult>
    reportIssue: RpcMethod<{ operation: 'login' | 'settings' | 'update' | 'library' | 'stream' }, { issueId: string }>
    openDevTools: RpcMethod<void, void>
    openLogDirectory: RpcMethod<void, void>
    recordEvent: RpcMethod<RuntimeTraceRecordEventParams, RuntimeTraceAckResult>
    recordBatch: RpcMethod<RuntimeTraceRecordBatchParams, RuntimeTraceRecordBatchResult>
    getPolicy: RpcMethod<void, RuntimeTraceProducerPolicy>
    flush: RpcMethod<void, RuntimeTraceFlushResult>
    getStatus: RpcMethod<void, RuntimeTraceStatus>
    exportBundle: RpcMethod<void, RuntimeTraceExport>
  }
  gamepad: {
    getSnapshot: RpcMethod<void, NativeInputSnapshotDto>
    configure: RpcMethod<Record<string, unknown>, void>
    syncConfig: RpcMethod<void, void>
    setBackground: RpcMethod<{ isBackground: boolean | null }, void>
    setStreamReady: RpcMethod<{ ready: boolean }, void>
    setUiCapture: RpcMethod<{ key: string, active: boolean, exclusive?: boolean }, void>
    setNativeKeyboardEditing: RpcMethod<{ editing: boolean }, void>
    setKeyboardObservation: RpcMethod<{ key: string, active: boolean }, void>
    setRawObservation: RpcMethod<{ enabled: boolean }, void>
    selectDevice: RpcMethod<{ id: string }, { selected: boolean }>
    setKeyboardState: RpcMethod<{ state: LogicalPadStateDto, uiState?: LogicalPadStateDto | null }, void>
    setVirtualState: RpcMethod<{ state: LogicalPadStateDto }, void>
    setSystemHome: RpcMethod<{ pressed: boolean }, void>
    rumble: RpcMethod<{ effect: GamepadRumbleEffectDto, source: 'game' | 'ui' | 'test' }, RumbleResult>
    stopRumble: RpcMethod<void, void>
    rescan: RpcMethod<void, void>
    setEnabled: RpcMethod<{ enabled: boolean }, { enabled: boolean }>
    isEnabled: RpcMethod<void, { enabled: boolean }>
  }
  nativeRtc: {
    updateDesktopUi: RpcMethod<{ sessionId: string, ready: boolean, hudVisible: boolean, modalVisible: boolean, mkbEnabled: boolean }, { state: 'PureDirect' | 'HudOverlay' | 'InteractiveModal' | 'Background' }>
    getCapabilities: RpcMethod<void, NativeRtcCapabilitiesResult>
    startSession: RpcMethod<NativeRtcStartParams, NativeRtcStartResult>
    closeSession: RpcMethod<NativeRtcCloseParams | void, NativeRtcCloseResult>
    getSnapshot: RpcMethod<void, NativeRtcSnapshotResult>
    updateControls: RpcMethod<NativeRtcUpdateControlsParams, NativeRtcSnapshotResult>
    setMicrophoneEnabled: RpcMethod<{ enabled: boolean }, NativeRtcSnapshotResult>
    sendInputPacket: RpcMethod<{ payload: number[] }, { accepted: boolean }>
    sendGamepadChanged: RpcMethod<{ added: boolean }, { sent: boolean }>
    sendTransaction: RpcMethod<{ id: string, data: unknown }, { sent: boolean }>
    sendText: RpcMethod<{ id: string, text: string }, { sent: boolean }>
    updateViewport: RpcMethod<{ width: number, height: number }, { sent: boolean }>
    requestKeyframe: RpcMethod<{ reason?: string } | void, { requested: boolean }>
  }
  system: {
    openExternal: RpcMethod<{ url: string }, void>
  }
  updater: {
    getChannel: RpcMethod<void, { channel: 'native-wip' }>
    setChannel: RpcMethod<{ channel: 'native-wip' }, { channel: 'native-wip' }>
    check: RpcMethod<
      void,
      {
        currentVersion: string
        updateAvailable: boolean
        version: string | null
        notes: string | null
        date: string | null
      }
    >
    downloadAndInstall: RpcMethod<void, { accepted: boolean }>
    relaunch: RpcMethod<void, { accepted: boolean }>
  }
}
