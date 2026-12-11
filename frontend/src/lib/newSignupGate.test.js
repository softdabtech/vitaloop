import { describe, expect, it } from 'vitest'
import { requiresNewEnSubscription, hasVerifiedEnCabinetAccess } from './newSignupGate.js'

const futureUser = { created_at: '2026-12-11T12:00:00.000Z' }
describe('future EN users must choose a paid or trial tier', () => {
  it('gates fresh EN users, not UA or pre-cutover accounts', () => {
    expect(requiresNewEnSubscription(futureUser, 'app.vitaloop.today')).toBe(true)
    expect(requiresNewEnSubscription(futureUser, 'ua.vitaloop.today')).toBe(false)
    expect(requiresNewEnSubscription({ created_at: '2026-12-10T23:59:59Z' }, 'app.vitaloop.today')).toBe(false)
  })
  it('refuses free, unknown, canceled and unverified plans', () => {
    for (const plan_key of ['free', 'personal', null]) {
      expect(hasVerifiedEnCabinetAccess({ plan_key, billing_status: 'trialing', has_active_subscription: true })).toBe(false)
    }
    expect(hasVerifiedEnCabinetAccess({ plan_key: 'essential', billing_status: 'free', has_active_subscription: false })).toBe(false)
    expect(hasVerifiedEnCabinetAccess({ plan_key: 'biohacker', billing_status: 'canceled', has_active_subscription: false })).toBe(false)
  })
  it('accepts server-confirmed trial and active plans for all three tiers', () => {
    for (const plan_key of ['essential', 'biohacker', 'nutritionist']) {
      for (const billing_status of ['active', 'trialing']) {
        expect(hasVerifiedEnCabinetAccess({ plan_key, billing_status, has_active_subscription: true })).toBe(true)
      }
    }
  })
})
