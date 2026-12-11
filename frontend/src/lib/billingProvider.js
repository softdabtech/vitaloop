/**
 * Canonical production topology (Mac RUNBOOK.md):
 * EN public site: vitaloop.today; EN Cab1 + Cab2: app.vitaloop.today.
 * UA public site + UA Cab1: ua.vitaloop.today; UA never uses /pro/.
 *
 * Payment provider is determined ONLY by the authenticated website hostname.
 * UI locale must never change billing infrastructure.
 */
export function billingProviderForHostname(hostname) {
  const host = String(hostname || '').toLowerCase()
  return host === 'ua.vitaloop.today' ? 'wayforpay' : 'creem'
}
