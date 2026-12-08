// zeroCounterMask 的位序固定；有位表示原计数明确为0，缺字段且无位保持缺证。
export const TRACE_ZERO_COUNTER_FIELDS = ['dropped', 'droppedEssential', 'ipcFailed', 'ipcTimedOut', 'producerRowOversized', 'payloadFailed', 'queueFull', 'rowOversized', 'writerUnavailable', 'ackMissing'] as const
export const BACKEND_ZERO_COUNTER_FIELDS = ['essentialDropped', 'keyDropped', 'ioDropped', 'ioFailures', 'oversizedDropped'] as const

function pick(value: unknown, keys: string[]): Record<string, unknown> {
  const source = value && typeof value === 'object' ? value as Record<string, unknown> : {}
  return Object.fromEntries(keys.filter(key => source[key] !== undefined).map(key => [key, source[key]]))
}

function measuredPrecision(value: unknown, key = ''): unknown {
  if (typeof value === 'number')
    return !key.endsWith('Ms') || Number.isInteger(value) ? value : Math.round(value * 100) / 100
  if (Array.isArray(value))
    return value.map(child => measuredPrecision(child, key))
  if (value && typeof value === 'object')
    return Object.fromEntries(Object.entries(value).map(([field, child]) => [field, measuredPrecision(child, key === 'counterMs' ? 'coverageMs' : field)]))
  return value
}

/** 成熟健康桶保留六段核心事实；重复详情由独立供给/异常/summary记录承担。 */
export function compactProductionHealth(payload: Record<string, unknown>, budgetFallback = false): Record<string, unknown> {
  const network = { ...(payload.network as Record<string, unknown> | undefined) }
  const arrival = network.receiveArrival as Record<string, unknown> | undefined
  if (arrival && !Array.isArray(arrival.packetDeltas)) {
    // 固定顺序保留未知位置null；紧凑生产桶复用v1合同，完整/异常样本保留命名字段。
    network.receiveArrival = {
      ...pick(arrival, ['state', 'transportSource', 'coverageMs', 'counterMs', 'resetReasons']),
      packetDeltas: [arrival.videoPacketsDelta ?? null, arrival.audioPacketsDelta ?? null, arrival.inboundPacketsDelta ?? null],
      byteDeltas: [arrival.inboundBytesDelta ?? null, arrival.outboundBytesDelta ?? null],
      packetAgeMaxMs: [arrival.maxVideoPacketAgeMs ?? null, arrival.maxAudioPacketAgeMs ?? null, arrival.maxPairPacketAgeMs ?? null],
      idleMaxMs: [arrival.maxVideoIdleMs ?? null, arrival.maxAudioIdleMs ?? null, arrival.maxInboundIdleMs ?? null],
    }
  }
  const frameSupply = { ...(payload.frameSupply as Record<string, unknown> | undefined) }
  delete frameSupply.windows
  delete frameSupply.totals
  const renderer = { ...(payload.renderer as Record<string, unknown> | undefined) }
  const timing = renderer.timing as Record<string, unknown> | undefined
  if (timing)
    renderer.timing = { duration: pick(timing.duration, ['count', 'p95Ms', 'p99Ms', 'maxMs']), interval: pick(timing.interval, ['count', 'p95Ms', 'p99Ms', 'maxMs']) }
  const gpuTiming = renderer.gpuTiming as Record<string, unknown> | undefined
  if (gpuTiming)
    renderer.gpuTiming = { ...gpuTiming, duration: pick(gpuTiming.duration, ['count', 'p95Ms', 'p99Ms', 'maxMs']) }
  let trace = pick(payload.trace, ['profile', ...TRACE_ZERO_COUNTER_FIELDS, 'backend', 'zeroCounterMask'])
  if (budgetFallback) {
    // 二次压缩用位图完整编码已观测的零计数，给合法故障字段留出行预算。
    if (trace.backend && typeof trace.backend === 'object')
      trace.backend = compactZeroCounters(trace.backend as Record<string, unknown>, BACKEND_ZERO_COUNTER_FIELDS)
    trace = compactZeroCounters(trace, TRACE_ZERO_COUNTER_FIELDS)
  }
  // 与正常measured投影保持0.01ms精度，覆盖旧counter/window中的浮点长尾。
  return measuredPrecision({
    ...payload,
    projection: 'compact',
    window: pick(payload.window, ['startMs', 'endMs', 'elapsedMs', 'sampleCount', 'validSampleCount', 'partial', 'resetReasons']),
    network,
    frameSupply,
    renderer,
    trace,
  }) as Record<string, unknown>
}

function compactZeroCounters(value: Record<string, unknown>, fields: readonly string[]): Record<string, unknown> {
  const compact = { ...value }
  let mask = typeof compact.zeroCounterMask === 'number' ? compact.zeroCounterMask : 0
  fields.forEach((key, index) => {
    if (compact[key] === 0) {
      mask |= 1 << index
      delete compact[key]
    }
  })
  if (mask)
    compact.zeroCounterMask = mask
  return JSON.stringify(compact).length < JSON.stringify(value).length ? compact : value
}

export function compactProductionSupply(payload: Record<string, unknown>): Record<string, unknown> {
  const decodedSupply = { ...(payload.decodedSupply as Record<string, unknown> | undefined) }
  for (const key of ['sent', 'acks', 'received', 'ackDeliveryMaxMs', 'ackDeliveryP95Ms', 'ackRoundTripP95Ms', 'workerObservationAgeMs'])
    delete decodedSupply[key]
  const timing = payload.timing as Record<string, unknown> | undefined
  return { ...payload, projection: 'compact', decodedSupply, timing: timing ? { readToSubmit: timing.readToSubmit } : undefined }
}

/** 输入留存窗和结果计数优先；重复范围与速率明细保留在完整投影。 */
export function compactProductionInputHealth(payload: Record<string, unknown>): Record<string, unknown> {
  const compact: Record<string, unknown> = { ...payload, projection: 'compact' }
  for (const key of ['pollingHz', 'publishedHz', 'intervalMs', 'scopeDepth', 'directions'])
    delete compact[key]
  if (compact.topScope === compact.scope)
    delete compact.topScope
  // 留存点数可由poll序号差分还原，尾部保留P95与最大值。
  compact.pollGap = pick(payload.pollGap, ['p95Ms', 'maxMs'])
  return compact
}
