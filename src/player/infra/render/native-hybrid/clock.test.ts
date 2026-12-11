import { expect, it } from 'vitest'
import { HybridClock } from './clock'

it('首帧直接定相，迟到的音频锚和 RTP 回绕均能接续，路由改变后从新锚开始', () => {
  const clock = new HybridClock()
  expect(clock.target(0xFFFFF968, 90)).toBe(90)
  expect(clock.mode).toBe('arrival')
  expect(clock.target(0xFFFFFFA0, 100, { rtp: 0xFFFFFF00, time: 96, ssrc: 7 })).toBe(100)
  expect(clock.target(1704, 122, { rtp: 704, time: 116, ssrc: 7 })).toBe(120)
  expect(clock.mode).toBe('audio-relative')
  expect(clock.resets).toBe(0)
  clock.reset()
  expect(clock.target(3504, 145, { rtp: 48, time: 140, ssrc: 8 })).toBe(145)
  expect(clock.target(5304, 167)).toBe(167)
  expect(clock.mode).toBe('arrival')
  expect(clock.resets).toBe(2)
})
