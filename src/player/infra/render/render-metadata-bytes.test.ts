import { describe, expect, it } from 'vitest'
import { renderMetadataBytes } from './render-metadata-bytes'

function oracle(message: Record<string, unknown>) {
  const { frame: _frame, track: _track, port: _port, ...metadata } = message
  return JSON.stringify(metadata).length * 2
}

describe('render metadata byte fidelity', () => {
  it('matches JSON UTF-16 for frame/ACK values and optional protocol extensions', () => {
    const numbers = [undefined, 0, -0, -1, 12.25, Number.NaN, Infinity, -Infinity, 1e-7, 1e21]
    const strings = ['', 'valid', '中文', 'quote"\\\n\t\b', '\uD800', '\uDC00', '😀']
    for (const value of [...numbers, ...strings, null, true, false]) {
      for (const type of ['frame', 'ack', 'clock']) {
        const message = { type, frame: { toJSON: () => {
          throw new Error('resource must stay excluded')
        } }, port: {}, track: {}, scope: { surfaceGeneration: 1, videoGeneration: 1, readerGeneration: value, linkEpoch: 1 }, timing: { sequence: value, readCount: 120, optional: undefined }, extension: value }
        expect(renderMetadataBytes(message)).toBe(oracle(message))
      }
    }
    for (const extension of [[1, undefined, Number.NaN], { nested: { deeper: { value: 123 } } }, new Date(0), { toJSON: () => 'quoted"' }]) {
      const message = { type: 'ack', extension, canvas: { test: 123 } }
      expect(renderMetadataBytes(message)).toBe(oracle(message))
    }
  })

  it('keeps each frame/ACK in the cumulative byte ledger through a scope change', () => {
    let expected = 0
    let actual = 0
    const scope = { surfaceGeneration: 1, videoGeneration: 1, readerGeneration: 1, linkEpoch: 1 }
    for (let sequence = 1; sequence <= 3600; sequence++) {
      if (sequence === 1800)
        scope.linkEpoch++
      for (const type of ['frame', 'ack']) {
        const message = { type, frame: {}, scope, sequence, observedAtMs: sequence * 1000 / 60 }
        expected += oracle(message)
        actual += renderMetadataBytes(message)
      }
    }
    expect(actual).toBe(expected)
  })

  it('matches JSON UTF-16 for deep nested snapshots and arrays without falling back early', () => {
    const snapshotReply = {
      type: 'snapshot',
      snapshot: {
        scope: { surfaceGeneration: 1, videoGeneration: 2, readerGeneration: 3, linkEpoch: 4 },
        renderEpoch: 1,
        observedAtEpochMs: 1796000000123.5,
        resources: {
          gpuObjects: 4,
          plan: { programKey: 'main:usm:1to1:deb1:col0', passes: 1, uploadStrategy: 'texImage2D', cachedPrograms: 1, programCompilations: 1, intermediateTarget: { precision: 'none', width: 0, height: 0, allocatedBytes: 0 } },
          decodedFrameSupply: {
            timestampOrder: { checked: 100, duplicates: 0, regressions: 1, lastRegression: [10, 200, 100] },
            diagnostics: { count: 1, samples: [{ sequence: 1, reasons: ['readWait', 'transfer'], times: [1, 2, undefined, Number.NaN] }] },
          },
        },
      },
    }
    expect(renderMetadataBytes(snapshotReply)).toBe(oracle(snapshotReply))
  })
})
