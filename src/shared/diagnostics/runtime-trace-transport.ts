import type { RuntimeTraceAckResult, RuntimeTraceRecordBatchResult, RuntimeTraceRecordEventParams } from '../rpc/runtimeTrace'

export interface TraceProducerQuota {
  maxPendingRows: number
  maxPendingBytes: number
  maxOutstandingRows: number
}

export const TRACE_TRANSPORT_BUDGET = {
  maxInFlight: 4,
  maxOutstandingRows: 256,
  maxOutstandingBytes: 524288,
  maxBatchRows: 16,
  maxBatchBytes: 65536,
  batchDelayMs: 8,
  timeoutMs: 2000,
  producers: {
    browser: { maxPendingRows: 32, maxPendingBytes: 262144, maxOutstandingRows: 36 },
    input: { maxPendingRows: 128, maxPendingBytes: 131072, maxOutstandingRows: 128 },
    execution: { maxPendingRows: 32, maxPendingBytes: 65536, maxOutstandingRows: 32 },
    runtimeHost: { maxPendingRows: 32, maxPendingBytes: 65536, maxOutstandingRows: 32 },
  },
} as const

interface Entry {
  params: RuntimeTraceRecordEventParams
  bytes: number
  urgent: boolean
  resolve: (ack: RuntimeTraceAckResult | undefined) => void
}

/** 单一运输账本；配额覆盖真实在途记录，超时继续占槽，同来源批次依回执推进。 */
export function createRuntimeTraceTransport(input: {
  writeBatch: (params: { records: RuntimeTraceRecordEventParams[] }) => Promise<RuntimeTraceRecordBatchResult>
  batchRows?: number
  batchDelayMs?: number
  ordered?: boolean
}) {
  const states = new Map<string, ReturnType<typeof createState>>()
  const budget = TRACE_TRANSPORT_BUDGET
  const batchRows = input.batchRows ?? budget.maxBatchRows
  const delayMs = input.batchDelayMs ?? budget.batchDelayMs
  let inFlight = 0
  let outstandingRows = 0
  let outstandingBytes = 0
  let peakOutstandingRows = 0
  let peakOutstandingBytes = 0
  let batches = 0
  let timer: ReturnType<typeof setTimeout> | undefined
  let draining = false
  let cursor = 0
  const waiters = new Set<() => void>()

  function createState(quota: TraceProducerQuota) {
    return {
      quota,
      pending: [] as Entry[],
      pendingBytes: 0,
      peakPendingBytes: 0,
      inFlight: 0,
      inFlightBatches: 0,
      inFlightBytes: 0,
      dropped: 0,
      droppedEssential: 0,
      coalesced: 0,
      profileFiltered: 0,
      ipcFailed: 0,
      ipcTimedOut: 0,
      ackMissing: 0,
      unknown: 0,
      producerRowOversized: 0,
      enqueued: 0,
      buffered: 0,
      filtered: 0,
      queueFull: 0,
      rowOversized: 0,
      writerUnavailable: 0,
      submittedBytes: 0,
      ackWaitMaxMs: 0,
      constructionCpuTotalMs: 0,
      constructionCpuMaxMs: 0,
      batchSendCpuMaxMs: 0,
    }
  }

  function capacity(state: ReturnType<typeof createState>, bytes = 0): boolean {
    return state.pending.length < state.quota.maxPendingRows
      && state.pending.length + state.inFlight < state.quota.maxOutstandingRows
      && state.pendingBytes + bytes <= state.quota.maxPendingBytes
      && outstandingRows < budget.maxOutstandingRows
      && outstandingBytes + bytes <= budget.maxOutstandingBytes
  }

  function evict(state: ReturnType<typeof createState>): boolean {
    const index = state.pending.findIndex(entry => entry.params.importance !== 'essential')
    if (index < 0)
      return false
    const [entry] = state.pending.splice(index, 1)
    state.pendingBytes -= entry!.bytes
    outstandingRows--
    outstandingBytes -= entry!.bytes
    state.dropped++
    entry!.resolve(undefined)
    return true
  }

  function notify(): void {
    waiters.forEach(resolve => resolve())
  }

  function schedule(urgent = false): void {
    if (urgent || delayMs === 0) {
      if (timer !== undefined)
        clearTimeout(timer)
      timer = undefined
      drain()
    }
    else if (timer === undefined) {
      timer = setTimeout(() => {
        timer = undefined
        drain()
      }, delayMs)
    }
  }

  function drain(): void {
    if (draining)
      return
    draining = true
    try {
      const sources = [...states.values()]
      while (inFlight < budget.maxInFlight) {
        // 关键记录优先取得来源 slot，来源内部继续 FIFO。
        const eligible = sources.filter(state => state.pending.length > 0 && (input.ordered === false || state.inFlight === 0))
        const state = eligible.find(state => state.pending.some(entry => entry.urgent))
          ?? eligible[cursor++ % eligible.length]
        if (!state)
          break
        const entries: Entry[] = []
        let bytes = 14 // {"records":[]}，每条记录另加逗号余量。
        while (state.pending.length > 0 && entries.length < batchRows) {
          const next = state.pending[0]!
          if (bytes + next.bytes + 1 > budget.maxBatchBytes)
            break
          entries.push(state.pending.shift()!)
          bytes += next.bytes + 1
          state.pendingBytes -= next.bytes
          state.inFlightBytes += next.bytes
        }
        state.inFlight += entries.length
        state.inFlightBatches++
        inFlight++
        batches++
        const timeout = setTimeout(() => {
          state.ipcTimedOut += entries.length
        }, budget.timeoutMs)
        const submittedAtMs = performance.now()
        state.submittedBytes += entries.reduce((sum, entry) => sum + entry.bytes, 0)
        const finish = (result?: RuntimeTraceRecordBatchResult) => {
          state.ackWaitMaxMs = Math.max(state.ackWaitMaxMs, performance.now() - submittedAtMs)
          clearTimeout(timeout)
          for (let i = 0; i < entries.length; i++) {
            const entry = entries[i]!
            const ack = result?.results?.[i]
            if (ack && ack.accepted === (ack.disposition === 'enqueued') && ['enqueued', 'buffered', 'filtered', 'queueFull', 'rowOversized', 'writerUnavailable'].includes(ack.disposition)) {
              state[ack.disposition]++
              entry.resolve(ack)
            }
            else {
              state.unknown++
              if (result)
                state.ackMissing++
              else state.ipcFailed++
              entry.resolve(undefined)
            }
            outstandingRows--
            outstandingBytes -= entry.bytes
          }
          state.inFlight -= entries.length
          state.inFlightBatches--
          state.inFlightBytes -= entries.reduce((sum, entry) => sum + entry.bytes, 0)
          inFlight--
          drain()
          notify()
        }
        try {
          void input.writeBatch({ records: entries.map(entry => entry.params) }).then(finish, () => finish())
        }
        catch { finish() }
        finally { state.batchSendCpuMaxMs = Math.max(state.batchSendCpuMaxMs, performance.now() - submittedAtMs) }
      }
    }
    finally { draining = false }
  }

  function producer(id: string, quota: TraceProducerQuota) {
    let state = states.get(id)
    if (!state) {
      state = createState(quota)
      states.set(id, state)
    }
    const source = state
    return {
      canRecord: () => capacity(source),
      makeRoomForEssential: () => evict(source),
      noteDrop(essential = false): void {
        source.dropped++
        source.droppedEssential += Number(essential)
      },
      noteOversized(): void { source.producerRowOversized++ },
      noteConstruction(durationMs: number): void {
        source.constructionCpuTotalMs += durationMs
        source.constructionCpuMaxMs = Math.max(source.constructionCpuMaxMs, durationMs)
      },
      enqueue(params: RuntimeTraceRecordEventParams, bytes: number, urgent = false, serialized = JSON.stringify(params)): Promise<RuntimeTraceAckResult | undefined> | undefined {
        if (bytes + 15 > budget.maxBatchBytes) {
          source.producerRowOversized++
          source.dropped++
          source.droppedEssential += Number(params.importance === 'essential')
          return
        }
        while (!capacity(source, bytes) && params.importance === 'essential' && evict(source)) {
          // 每次释放一条非关键记录，质量账本保留缺口。
        }
        if (!capacity(source, bytes)) {
          source.dropped++
          source.droppedEssential += Number(params.importance === 'essential')
          return
        }
        const result = new Promise<RuntimeTraceAckResult | undefined>((resolve) => {
          // 捕获与旧IPC相同的JSON值，后续对象变化不会改写排队期间的源事实。
          source.pending.push({ params: JSON.parse(serialized) as RuntimeTraceRecordEventParams, bytes, urgent, resolve })
        })
        source.pendingBytes += bytes
        source.peakPendingBytes = Math.max(source.peakPendingBytes, source.pendingBytes)
        outstandingRows++
        outstandingBytes += bytes
        peakOutstandingRows = Math.max(peakOutstandingRows, outstandingRows)
        peakOutstandingBytes = Math.max(peakOutstandingBytes, outstandingBytes)
        schedule(urgent)
        return result
      },
      cancelPending(): void {
        for (const entry of source.pending) {
          entry.resolve({ accepted: false, disposition: 'filtered' })
          outstandingRows--
          outstandingBytes -= entry.bytes
          source.profileFiltered++
        }
        source.pending.length = 0
        source.pendingBytes = 0
        if (outstandingRows === 0 && timer !== undefined) {
          clearTimeout(timer)
          timer = undefined
        }
        notify()
      },
      flush: (timeoutMs: number = budget.timeoutMs) => flush(timeoutMs, () => source.pending.length + source.inFlight === 0),
      snapshot: () => ({
        pending: source.pending.length,
        pendingBytes: source.pendingBytes,
        peakPendingBytes: source.peakPendingBytes,
        inFlight: source.inFlightBatches,
        inFlightRows: source.inFlight,
        inFlightBytes: source.inFlightBytes,
        dropped: source.dropped,
        droppedEssential: source.droppedEssential,
        producerRowOversized: source.producerRowOversized,
        ipcFailed: source.ipcFailed,
        ipcTimedOut: source.ipcTimedOut,
        ackMissing: source.ackMissing,
        unknown: source.unknown,
        enqueued: source.enqueued,
        buffered: source.buffered,
        filtered: source.filtered,
        queueFull: source.queueFull,
        rowOversized: source.rowOversized,
        writerUnavailable: source.writerUnavailable,
        submittedBytes: source.submittedBytes,
        ackWaitMaxMs: source.ackWaitMaxMs,
        constructionCpuTotalMs: source.constructionCpuTotalMs,
        constructionCpuMaxMs: source.constructionCpuMaxMs,
        batchSendCpuMaxMs: source.batchSendCpuMaxMs,
        qualityDegraded: source.dropped > 0 || source.unknown > 0 || source.queueFull > 0 || source.rowOversized > 0 || source.writerUnavailable > 0,
      }),
    }
  }

  function flush(timeoutMs: number, idle = () => outstandingRows === 0): Promise<boolean> {
    schedule(true)
    if (idle())
      return Promise.resolve(true)
    return new Promise((resolve) => {
      let timeout: ReturnType<typeof setTimeout>
      const check = () => {
        if (idle()) {
          clearTimeout(timeout)
          waiters.delete(check)
          resolve(true)
        }
      }
      timeout = setTimeout(() => {
        waiters.delete(check)
        resolve(false)
      }, timeoutMs)
      waiters.add(check)
    })
  }

  return {
    producer,
    flush: (timeoutMs: number = budget.timeoutMs) => flush(timeoutMs),
    summary: () => {
      const sources = [...states.values()]
      const sum = (key: 'inFlight' | 'pendingBytes' | 'dropped' | 'droppedEssential' | 'ipcFailed' | 'ipcTimedOut' | 'ackMissing' | 'producerRowOversized' | 'enqueued' | 'buffered' | 'filtered' | 'queueFull' | 'rowOversized' | 'writerUnavailable') => sources.reduce((total, state) => total + state[key], 0)
      return {
        inFlight: sources.reduce((total, state) => total + state.inFlightBatches, 0),
        pending: sources.reduce((total, state) => total + state.pending.length, 0),
        pendingBytes: sum('pendingBytes'),
        peakPendingBytes: peakOutstandingBytes,
        dropped: sum('dropped'),
        droppedEssential: sum('droppedEssential'),
        ipcFailed: sum('ipcFailed'),
        ipcTimedOut: sum('ipcTimedOut'),
        ackMissing: sum('ackMissing'),
        producerRowOversized: sum('producerRowOversized'),
        enqueued: sum('enqueued'),
        buffered: sum('buffered'),
        filtered: sum('filtered'),
        queueFull: sum('queueFull'),
        rowOversized: sum('rowOversized'),
        writerUnavailable: sum('writerUnavailable'),
        submittedBytes: sources.reduce((total, state) => total + state.submittedBytes, 0),
        constructionCpuTotalMs: sources.reduce((total, state) => total + state.constructionCpuTotalMs, 0),
        constructionCpuMaxMs: Math.max(0, ...sources.map(state => state.constructionCpuMaxMs)),
        batchSendCpuMaxMs: Math.max(0, ...sources.map(state => state.batchSendCpuMaxMs)),
        ackWaitMaxMs: Math.max(0, ...sources.map(state => state.ackWaitMaxMs)),
        qualityDegraded: sources.some(state => state.dropped > 0 || state.unknown > 0 || state.queueFull > 0 || state.rowOversized > 0 || state.writerUnavailable > 0),
      }
    },
    snapshot: () => ({ inFlight, outstandingRows, outstandingBytes, peakOutstandingRows, peakOutstandingBytes, batches, producers: Object.fromEntries([...states].map(([id, state]) => [id, {
      pending: state.pending.length,
      inFlight: state.inFlightBatches,
      inFlightRows: state.inFlight,
      dropped: state.dropped,
      droppedEssential: state.droppedEssential,
      unknown: state.unknown,
      ipcFailed: state.ipcFailed,
      ipcTimedOut: state.ipcTimedOut,
      ackMissing: state.ackMissing,
      enqueued: state.enqueued,
      buffered: state.buffered,
      filtered: state.filtered,
      queueFull: state.queueFull,
      rowOversized: state.rowOversized,
      writerUnavailable: state.writerUnavailable,
    }])) }),
  }
}

export type RuntimeTraceTransport = ReturnType<typeof createRuntimeTraceTransport>
export type RuntimeTraceProducer = ReturnType<RuntimeTraceTransport['producer']>
