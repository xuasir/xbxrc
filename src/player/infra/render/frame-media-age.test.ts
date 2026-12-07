import { describe, expect, it } from 'vitest'
import { FrameMediaAge } from './frame-media-age'

describe('relative media age', () => {
  it('finds stale catchup frames despite fast local delivery and follows them to the latest frame', () => {
    const age = new FrameMediaAge()
    for (let i = 0; i < 12; i++)
      age.observe(i * 16667, 1000 + i * 1000 / 60)
    expect(age.observe(12 * 16667, 1400)).toMatchObject({ state: 'relative', lowerBoundMs: expect.closeTo(200, 1) })
    let latest
    for (let i = 13; i <= 25; i++)
      latest = age.observe(i * 16667, 1400 + i - 12)
    expect(latest?.lowerBoundMs).toBeLessThan(1)
  })

  it('requalifies clock discontinuity and keeps missing, constant and implausibly fast timestamps unknown', () => {
    for (const timestamp of [0, Number.NaN]) {
      const age = new FrameMediaAge()
      for (let i = 0; i < 20; i++)
        expect(age.observe(timestamp, i * 16.67).state).not.toBe('relative')
    }
    const age = new FrameMediaAge()
    for (let i = 0; i < 10; i++)
      age.observe(i * 16667, i * 16.67)
    expect(age.observe(0, 200).state).toBe('unknown')
    expect(age.observe(1000, 216).state).toBe('unknown')
    expect(age.observe(1e6, 2000).state).toBe('unknown')
  })

  it('keeps bounded history stable over long sessions and local timestamp quantization', () => {
    const age = new FrameMediaAge()
    for (let i = 0; i < 60 * 600; i++) {
      const result = age.observe(i * 16667, Math.round(i * 1000 / 60 + (i % 2 ? 4 : -4)))
      if (i > 6)
        expect(result.lowerBoundMs).toBeLessThan(10)
    }
  })
})
