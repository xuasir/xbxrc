import type { RuntimeTraceProducerPolicy, RuntimeTraceRecordEventParams } from '../shared/rpc/runtimeTrace'
import { projectProductionTracePayload } from '../shared/diagnostics/production-trace-contract'
import { createRuntimeTraceTransport, TRACE_TRANSPORT_BUDGET } from '../shared/diagnostics/runtime-trace-transport'
import { rpc } from './rpc'

export const runtimeTraceTransport = createRuntimeTraceTransport({ writeBatch: params => rpc.runtimeTrace.recordBatch(params) })
let profile: RuntimeTraceProducerPolicy['profile'] | undefined
const encoder = new TextEncoder()

export function configureRuntimeTraceTransport(policy: RuntimeTraceProducerPolicy): void {
  profile = policy.profile
  if (profile === 'off') {
    for (const [id, quota] of Object.entries(TRACE_TRANSPORT_BUDGET.producers))
      runtimeTraceTransport.producer(id, quota).cancelPending()
  }
}

/** 输入与生命周期维持原 Rust 分类和采样；仅已确认 off 的配置前置过滤。 */
export function recordStreamTrace(producerId: 'input' | 'execution' | 'runtimeHost', params: RuntimeTraceRecordEventParams) {
  if (profile === 'off')
    return Promise.resolve(undefined)
  const producer = runtimeTraceTransport.producer(producerId, TRACE_TRANSPORT_BUDGET.producers[producerId])
  if (!producer.canRecord()) {
    producer.noteDrop(params.importance === 'essential')
    return Promise.resolve(undefined)
  }
  const startedAtMs = performance.now()
  try {
    const record = profile === 'production' && params.payload && typeof params.payload === 'object' && !Array.isArray(params.payload)
      ? { ...params, payload: projectProductionTracePayload(params.event, params.payload as Record<string, unknown>) }
      : params
    const serialized = JSON.stringify(record)
    const bytes = encoder.encode(serialized).byteLength
    return producer.enqueue(record, bytes, producerId === 'execution' || params.importance === 'essential', serialized) ?? Promise.resolve(undefined)
  }
  catch {
    producer.noteDrop(params.importance === 'essential')
    return Promise.resolve(undefined)
  }
  finally { producer.noteConstruction(performance.now() - startedAtMs) }
}
