import type { RuntimeTraceAckResult, RuntimeTraceEventDescriptor, RuntimeTraceProducerPolicy, RuntimeTraceRecordEventParams } from '@shared/rpc/runtimeTrace'
import type { RuntimeTraceTransport } from '../../shared/diagnostics/runtime-trace-transport'
import { compactProductionHealth, compactProductionInputHealth, compactProductionSupply } from '../../shared/diagnostics/production-health-budget'
import { productionTraceEvents, projectProductionTracePayload } from '../../shared/diagnostics/production-trace-contract'
import { createRuntimeTraceTransport, TRACE_TRANSPORT_BUDGET } from '../../shared/diagnostics/runtime-trace-transport'

type TraceProfile = 'off' | 'production' | 'dev'
export type BrowserTracePayload = Record<string, unknown> | (() => Record<string, unknown>)
export interface BrowserTraceRecordOptions { intervalManaged?: boolean, importance?: RuntimeTraceRecordEventParams['importance'], sessionId?: string | null }

const OBSERVATION_EVENTS = new Set([
  'browserWebRtcStatsObserved',
  'browserObservationConsumed',
  'renderTelemetryObserved',
  'renderCauseClassified',
  'recoveryCauseClassified',
  'panelStatsObserved',
  'browserMediaResourcesSnapshot',
])
// 配置读取失败时的安全默认值；正常启动使用 Rust 返回的有效 descriptor。
const DEFAULT_EVENTS = productionTraceEvents as RuntimeTraceEventDescriptor[]

/** 准入先于构造；字节预算、超时与 Rust 入队回执分别计数。 */
export function createBrowserRuntimeTrace(input: {
  write?: (params: RuntimeTraceRecordEventParams) => Promise<unknown>
  transport?: RuntimeTraceTransport
  context: () => { sessionId: string | null, runtimeGeneration: number, clientGeneration: number }
}) {
  let profile: TraceProfile = import.meta.env.DEV ? 'dev' : 'off'
  let descriptors = new Map(DEFAULT_EVENTS.map(event => [event.event, event]))
  // 单条 writer 兼容旧调用与受控保真基线，正式装配共享批量运输。
  const transport = input.transport ?? createRuntimeTraceTransport({
    batchRows: 1,
    batchDelayMs: 0,
    ordered: false,
    writeBatch: async ({ records }) => ({ results: [await input.write!(records[0]!) as RuntimeTraceAckResult] }),
  })
  const producer = transport.producer('browser', TRACE_TRANSPORT_BUDGET.producers.browser)
  let coalesced = 0
  let profileFiltered = 0
  let payloadFailed = 0
  const sampled = new Map<string, number>()
  const encoder = new TextEncoder()

  const api = {
    configure(mode: unknown): void {
      const normalized = typeof mode === 'string' ? mode.trim().toLowerCase() : ''
      profile = ['off', 'none', '0'].includes(normalized)
        ? 'off'
        : ['dev', 'debug', 'verbose', 'trace'].includes(normalized) && import.meta.env.DEV
            ? 'dev'
            : ['production', 'prod', 'minimal', 'standard', 'dev', 'debug', 'verbose', 'trace'].includes(normalized) ? 'production' : 'off'
      if (profile === 'off') {
        profileFiltered += producer.snapshot().pending
        producer.cancelPending()
      }
      sampled.clear()
    },
    configurePolicy(policy: RuntimeTraceProducerPolicy): void {
      descriptors = new Map(policy.events.map(event => [event.event, event]))
      api.configure(policy.profile)
    },
    record(event: string, payload: BrowserTracePayload, options: BrowserTraceRecordOptions = {}): boolean {
      const observation = OBSERVATION_EVENTS.has(event)
      if (profile === 'off' || (profile === 'production' && observation)) {
        profileFiltered++
        return false
      }
      const startedAtMs = performance.now()
      try {
        const context = input.context()
        const observedAtMs = performance.now()
        const descriptor = descriptors.get(event)
        const key = `${event}:${context.sessionId}:${context.runtimeGeneration}:${context.clientGeneration}`
        if (!options.intervalManaged && descriptor?.intervalMs && sampled.has(key) && observedAtMs - sampled.get(key)! < descriptor.intervalMs) {
          coalesced++
          return false
        }
        const priority = options.importance ?? descriptor?.importance ?? (observation ? 'debug' : 'essential')
        if (!producer.canRecord() && !(priority === 'essential' && producer.makeRoomForEssential())) {
          producer.noteDrop(priority === 'essential')
          return false
        }
        let value: Record<string, unknown>
        try {
          value = typeof payload === 'function' ? payload() : payload
          if (profile === 'production') {
            value = projectProductionTracePayload(event, value)
            if (event === 'browserPlaybackHealthObserved')
              value = compactProductionHealth(value)
          }
        }
        catch {
          payloadFailed++
          producer.noteDrop(priority === 'essential')
          return false
        }
        const params: RuntimeTraceRecordEventParams = {
          event,
          sessionId: options.sessionId ?? (typeof value.sessionId === 'string' ? value.sessionId : context.sessionId),
          category: descriptor?.category,
          importance: priority,
          dimension: descriptor?.dimension ?? 'frontend',
          payload: { clockDomain: 'monotonic', observedAtMs, runtimeGeneration: context.runtimeGeneration, clientGeneration: context.clientGeneration, ...value },
        }
        let bytes: number
        let serialized: string
        try {
          serialized = JSON.stringify(params)
          bytes = encoder.encode(serialized).byteLength
        }
        catch {
          payloadFailed++
          producer.noteDrop(priority === 'essential')
          return false
        }
        if (bytes > (profile === 'production' ? descriptor?.maxRowBytes ?? 65536 : 65536) - 256) {
          if (profile === 'production' && (event === 'browserPlaybackHealthObserved' || event === 'decodedFrameSupplyObserved' || event === 'inputUiHealthObserved')) {
            params.payload = event === 'browserPlaybackHealthObserved'
              ? compactProductionHealth(params.payload as Record<string, unknown>, true)
              : (event === 'decodedFrameSupplyObserved' ? compactProductionSupply : compactProductionInputHealth)(params.payload as Record<string, unknown>)
            serialized = JSON.stringify(params)
            bytes = encoder.encode(serialized).byteLength
          }
        }
        if (bytes > (profile === 'production' ? descriptor?.maxRowBytes ?? 65536 : 65536) - 256) {
          producer.noteOversized()
          producer.noteDrop(priority === 'essential')
          return false
        }
        if (!producer.enqueue(params, bytes, priority === 'essential', serialized))
          return false
        sampled.set(key, observedAtMs)
        // 采样 slot 按事件/资源代次有界，旧 client 的 slot 随重建释放。
        if (sampled.size > 64)
          sampled.delete(sampled.keys().next().value!)
        return true
      }
      finally { producer.noteConstruction(performance.now() - startedAtMs) }
    },
    flush: (timeoutMs = 2000) => producer.flush(timeoutMs),
    snapshot: () => ({ profile, coalesced, profileFiltered, payloadFailed, ...producer.snapshot() }),
  }
  return api
}
