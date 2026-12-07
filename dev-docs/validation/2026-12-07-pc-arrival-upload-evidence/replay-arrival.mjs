import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { BrowserReceiveArrivalProjection } from '../../../src/player/app/stats/browser-arrival.ts'

const source = new URL('../../../runtime-logs/runtime-trace-1796622390528-1.jsonl', import.meta.url)
const bytes = readFileSync(source)
const rows = bytes.toString().trim().split('\n').map(line => JSON.parse(line))
const timeOriginMs = rows.find(row => row.event === 'playbackObservationManifest' && row.payload.clock)?.payload.clock.timeOriginMs
const previousOrigin = Object.getOwnPropertyDescriptor(performance, 'timeOrigin')
Object.defineProperty(performance, 'timeOrigin', { configurable: true, value: timeOriginMs })
try {
  const projection = new BrowserReceiveArrivalProjection()
  const results = []
  for (const row of rows) {
    if (row.event !== 'browserWebRtcStatsObserved') continue
    const arrival = projection.observe(row.payload)
    if ([693, 720, 725, 732, 745].includes(row.seq)) results.push({ sourceSequence: row.seq, sampleId: row.payload.sampleId, sampledAtMs: row.payload.sampledAtMs, receiveArrival: arrival })
  }
  const output = { source: 'runtime-logs/runtime-trace-1796622390528-1.jsonl', sha256: createHash('sha256').update(bytes).digest('hex'), timeOriginMs, results, audioLastPacketClock: 'unavailable in original capture' }
  writeFileSync(new URL('./arrival-replay.json', import.meta.url), `${JSON.stringify(output, null, 2)}\n`)
  if (results[2].receiveArrival.videoIdleMs !== 251 || results[3].receiveArrival.videoIdleMs !== 504 || results[3].receiveArrival.inboundIdleMs !== 253 || results[3].receiveArrival.outboundBytesDelta !== 391 || results[4].receiveArrival.state !== 'receiving') throw new Error('arrival replay diverged from source counters')
  process.stdout.write('PASS: original arrival hole 251/253ms, ingress idle253ms, egress391B, recovery\n')
}
finally {
  if (previousOrigin) Object.defineProperty(performance, 'timeOrigin', previousOrigin)
  else delete performance.timeOrigin
}
