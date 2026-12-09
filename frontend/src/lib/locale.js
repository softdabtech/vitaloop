const CANONICAL_HOST_LOCALES = Object.freeze({
  'vitaloop.today': 'en',
  'app.vitaloop.today': 'en',
  'ua.vitaloop.today': 'uk',
})

export function resolveCanonicalHostnameLocale(hostname) {
  return CANONICAL_HOST_LOCALES[String(hostname || '').toLowerCase()] || null
}

function getSearchParams(search) {
  return search instanceof URLSearchParams ? search : new URLSearchParams(search || '')
}

export function resolveLocaleForLocation({ hostname = '', pathname = '/', search = '', storedLocale = null } = {}) {
  const canonicalLocale = resolveCanonicalHostnameLocale(hostname)
  if (canonicalLocale) return canonicalLocale

  const normalizedPathname = String(pathname || '').replace(/\/+$/, '') || '/'
  const searchParams = getSearchParams(search)
  if (
    normalizedPathname === '/uk' || normalizedPathname.startsWith('/uk/') ||
    normalizedPathname === '/ua' || normalizedPathname.startsWith('/ua/') ||
    searchParams.get('lang') === 'uk' || searchParams.get('locale') === 'uk'
  ) {
    return 'uk'
  }

  return storedLocale || 'en'
}

export function resolveAuthLocaleForLocation({ hostname = '', search = '' } = {}) {
  const canonicalLocale = resolveCanonicalHostnameLocale(hostname)
  if (canonicalLocale) return canonicalLocale

  const searchParams = getSearchParams(search)
  return searchParams.get('lang') === 'uk' || searchParams.get('locale') === 'uk'
    ? 'uk'
    : 'en'
}

export function getCurrentLocale() {
  if (typeof window === 'undefined') return 'en'

  const hostname = window.location.hostname
  const canonicalLocale = resolveCanonicalHostnameLocale(hostname)
  if (canonicalLocale) return canonicalLocale

  let storedLocale = null
  try {
    storedLocale = window.localStorage.getItem('vitaloop:locale')
  } catch {
    // Private browsing or storage policies must not block locale resolution.
  }

  return resolveLocaleForLocation({
    hostname,
    pathname: window.location.pathname,
    search: window.location.search,
    storedLocale,
  })
}

export function getAuthLocale() {
  if (typeof window === 'undefined') return 'en'
  return resolveAuthLocaleForLocation({
    hostname: window.location.hostname,
    search: window.location.search,
  })
}

export function isUkrainianLocale(locale = getCurrentLocale()) {
  return String(locale || '').toLowerCase().startsWith('uk')
}

export function getAcceptLanguage(locale = getCurrentLocale()) {
  return isUkrainianLocale(locale) ? 'uk-UA,uk;q=0.9,en;q=0.6' : 'en-US,en;q=0.9'
}

