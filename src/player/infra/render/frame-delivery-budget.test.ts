import { describe, expect, it } from 'vitest'
import { FrameDeliveryBudget } from './frame-delivery-budget'

describe('decoded frame delivery age', () => {
  it('uses two source frames after reliable cadence and preserves sparse/zero clock safety', () => {
    const budget = new FrameDeliveryBudget()
    for (let i = 0; i < 6; i++)
      expect(budget.observe(i * 1000000 / 60)).toBe(50)
    expect(budget.observe(6000000 / 60)).toBeCloseTo(1000 / 30)
    expect(budget.observe(0)).toBe(50)
    expect(budget.observe(0)).toBe(50)
    expect(budget.observe(Number.NaN)).toBe(50)
  })

  it('bounds high/low source rates and resets after timestamp discontinuity', () => {
    for (const [fps, expected] of [[120, 20], [30, 50]]) {
      const budget = new FrameDeliveryBudget()
      for (let i = 0; i <= 8; i++)
        budget.observe(i * 1000000 / fps!)
      expect(budget.budgetMs).toBe(expected)
      expect(budget.observe(2000000)).toBe(50)
    }
  })

  it.each([0, Number.NaN])('uses stable duration when timestamp %s provides no cadence', (timestamp) => {
    const budget = new FrameDeliveryBudget()
    for (let i = 0; i < 5; i++)
      expect(budget.observe(timestamp, 1000000 / 60)).toBe(50)
    expect(budget.observe(timestamp, 1000000 / 60)).toBeCloseTo(1000 / 30)
    for (const duration of [undefined, null, 0, -1, Number.NaN, Number.POSITIVE_INFINITY, 5000, 100000]) {
      expect(budget.observe(timestamp, duration)).toBe(50)
      for (let i = 0; i < 6; i++)
        budget.observe(timestamp, 1000000 / 60)
      expect(budget.budgetMs).toBeCloseTo(1000 / 30)
    }
    expect(budget.observe(timestamp, 1000000 / 30)).toBe(50)
  })

  it('takes new evidence on source changes and gives timestamp discontinuities priority', () => {
    const budget = new FrameDeliveryBudget()
    for (let i = 0; i < 6; i++)
      budget.observe(0, 1000000 / 60)
    expect(budget.budgetMs).toBeCloseTo(1000 / 30)
    for (let i = 1; i < 6; i++)
      expect(budget.observe(i * 1000000 / 60, 1000000 / 30)).toBe(50)
    expect(budget.observe(6000000 / 60, 1000000 / 30)).toBeCloseTo(1000 / 30)
    for (let i = 0; i < 5; i++)
      expect(budget.observe(6000000 / 60, 1000000 / 60)).toBe(50)
    expect(budget.observe(6000000 / 60, 1000000 / 60)).toBeCloseTo(1000 / 30)
    expect(budget.observe(0, 1000000 / 60)).toBe(50)
    expect(budget.observe(2000000, 1000000 / 60)).toBe(50)
    expect(budget.observe(2001000, 1000000 / 60)).toBe(50)
  })
})
