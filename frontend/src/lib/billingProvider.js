/**
 * Billing provider is selected by the first-party host only. Browser
 * language preference must never route payment to the other provider.
 */
export function billingProviderForHostname(hostname) {
  return String(hostname || '').toLowerCase() === 'ua.vitaloop.today'
    ? 'wayforpay'
    : 'creem'
}
