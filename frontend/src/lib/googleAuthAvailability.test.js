import { describe, expect, it } from 'vitest'
import { isGoogleAuthEnabled } from './googleAuthAvailability.js'

describe('Google OAuth availability', () => {
  it('does not advertise a provider that is not configured', () => {
    for (const value of [undefined, '', 'false', '0', 'TRUE']) {
      expect(isGoogleAuthEnabled(value)).toBe(false)
    }
  })
  it('shows Google only when explicitly enabled', () => {
    expect(isGoogleAuthEnabled('true')).toBe(true)
  })
})
