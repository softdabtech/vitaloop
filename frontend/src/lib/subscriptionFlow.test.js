import { describe, expect, it } from 'vitest'
import { buildNewAccountSubscriptionPath } from './subscriptionFlow.js'

describe('new account subscription handoff', () => {
  it('requires subscription for signup with no return URL', () => {
    expect(buildNewAccountSubscriptionPath()).toBe('/subscription?source=signup')
  })

  it('rejects attempts to skip pricing by returning directly to Cab1', () => {
    expect(buildNewAccountSubscriptionPath('/dashboard')).toBe('/subscription?source=signup')
    expect(buildNewAccountSubscriptionPath('/onboarding')).toBe('/subscription?source=signup')
    expect(buildNewAccountSubscriptionPath('/lab-plan?source=symptom-intake')).toBe('/subscription?source=signup')
    expect(buildNewAccountSubscriptionPath('//evil.example/path')).toBe('/subscription?source=signup')
  })

  it('preserves only allowed plan and billing cycle for the pricing handoff', () => {
    expect(buildNewAccountSubscriptionPath('/subscription?plan=personal&billing=yearly'))
      .toBe('/subscription?source=signup&plan=personal&billing=yearly')
    expect(buildNewAccountSubscriptionPath('/subscription?plan=practitioner&billing=monthly'))
      .toBe('/subscription?source=signup&plan=practitioner&billing=monthly')
    expect(buildNewAccountSubscriptionPath('/subscription?plan=evil&billing=evil&next=%2Fdashboard'))
      .toBe('/subscription?source=signup')
  })
})
