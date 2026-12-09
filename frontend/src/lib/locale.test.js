import { describe, expect, it } from 'vitest'
import { resolveAuthLocaleForLocation, resolveLocaleForLocation } from './locale.js'

describe('canonical hostname locale', () => {
  it.each(['vitaloop.today', 'app.vitaloop.today'])(
    '%s defaults auth and Cab1 to English',
    (hostname) => {
      expect(resolveAuthLocaleForLocation({ hostname })).toBe('en')
      expect(resolveLocaleForLocation({ hostname, pathname: '/dashboard' })).toBe('en')
    },
  )

  it('keeps English login and Cab1 English with ?lang=uk', () => {
    expect(resolveAuthLocaleForLocation({ hostname: 'app.vitaloop.today', search: '?lang=uk' })).toBe('en')
    expect(resolveLocaleForLocation({ hostname: 'app.vitaloop.today', pathname: '/dashboard', search: '?lang=uk' })).toBe('en')
  })

  it('keeps English login and Cab1 English with ?locale=uk and stale Ukrainian storage', () => {
    expect(resolveAuthLocaleForLocation({ hostname: 'app.vitaloop.today', search: '?locale=uk' })).toBe('en')
    expect(resolveLocaleForLocation({ hostname: 'app.vitaloop.today', pathname: '/dashboard', search: '?locale=uk', storedLocale: 'uk' })).toBe('en')
    expect(resolveLocaleForLocation({ hostname: 'app.vitaloop.today', pathname: '/uk/dashboard', storedLocale: 'uk' })).toBe('en')
  })

  it('defaults UA auth and Cab1 to Ukrainian', () => {
    expect(resolveAuthLocaleForLocation({ hostname: 'ua.vitaloop.today' })).toBe('uk')
    expect(resolveLocaleForLocation({ hostname: 'ua.vitaloop.today', pathname: '/dashboard' })).toBe('uk')
  })

  it('keeps UA auth and Cab1 Ukrainian with English query and stale English storage', () => {
    expect(resolveAuthLocaleForLocation({ hostname: 'ua.vitaloop.today', search: '?lang=en' })).toBe('uk')
    expect(resolveAuthLocaleForLocation({ hostname: 'ua.vitaloop.today', search: '?locale=en' })).toBe('uk')
    expect(resolveLocaleForLocation({
      hostname: 'ua.vitaloop.today',
      pathname: '/dashboard',
      search: '?lang=en',
      storedLocale: 'en',
    })).toBe('uk')
  })

  it('retains query and stored-locale fallbacks on non-production hosts', () => {
    expect(resolveAuthLocaleForLocation({ hostname: 'localhost', search: '?locale=uk' })).toBe('uk')
    expect(resolveAuthLocaleForLocation({ hostname: 'localhost', search: '' })).toBe('en')
    expect(resolveLocaleForLocation({ hostname: 'localhost', pathname: '/dashboard', storedLocale: 'uk' })).toBe('uk')
  })
})
