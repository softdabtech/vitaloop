import { describe, expect, it } from 'vitest'
import { billingProviderForHostname } from './billingProvider.js'
import { buildNewSignupDestination } from './subscriptionFlow.js'

describe('payment provider is selected by hostname', () => {
  it('uses Creem for vitaloop.today regardless of locale preference', () => {
    expect(billingProviderForHostname('vitaloop.today')).toBe('creem')
    expect(billingProviderForHostname('app.vitaloop.today', 'en')).toBe('creem')
  })

  it('uses WayForPay exclusively on the Ukrainian public hostname', () => {
    expect(billingProviderForHostname('ua.vitaloop.today')).toBe('wayforpay')
    expect(billingProviderForHostname('UA.VITALOOP.TODAY')).toBe('wayforpay')
    // The EN cabinet stays on Creem even if a user selects Ukrainian UI language.
    expect(billingProviderForHostname('app.vitaloop.today', 'uk')).toBe('creem')
    expect(billingProviderForHostname('vitaloop.today', 'uk')).toBe('creem')
  })

  it('does not confuse lookalike domains with the Ukrainian service', () => {
    expect(billingProviderForHostname('ua.vitaloop.today.example.org')).toBe('creem')
  })
})

describe('new signup handoff', () => {
  it('requires pricing rather than going straight to a cabinet', () => {
    expect(buildNewSignupDestination()).toBe('/subscription?source=signup')
    expect(buildNewSignupDestination('/dashboard')).toBe('/subscription?source=signup')
    expect(buildNewSignupDestination('/onboarding')).toBe('/subscription?source=signup')
    expect(buildNewSignupDestination('/lab-plan?source=symptom-intake')).toBe('/subscription?source=signup')
    expect(buildNewSignupDestination('//example.org')).toBe('/subscription?source=signup')
  })

  it('preserves canonical EN tier choices only', () => {
    expect(buildNewSignupDestination('/subscription?plan=nutritionist&billing=yearly'))
      .toBe('/subscription?source=signup&plan=nutritionist&billing=yearly')
    expect(buildNewSignupDestination('/subscription?plan=essential&billing=monthly'))
      .toBe('/subscription?source=signup&plan=essential&billing=monthly')
    expect(buildNewSignupDestination('/subscription?plan=oldpremium&billing=weekly'))
      .toBe('/subscription?source=signup')
  })
})
