/**
 * Public domains own their respective billing providers.
 * The shared app.vitaloop.today host also serves the historic UA handoff:
 * until source-site provenance is stored server-side, preserve its existing
 * Ukrainian locale fallback instead of sending Ukrainian customers to Creem.
 */
export function billingProviderForHostname(hostname, locale = 'en') {
  const host = String(hostname || '').toLowerCase()
  if (host === 'ua.vitaloop.today') return 'wayforpay'
  if (host === 'app.vitaloop.today' && String(locale || '').toLowerCase().startsWith('uk')) {
    return 'wayforpay'
  }
  return 'creem'
}
