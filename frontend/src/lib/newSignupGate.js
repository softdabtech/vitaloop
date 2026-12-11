// EN release cutover. Existing pre-cutover accounts retain legacy access.
// This is a navigation safeguard only; backend entitlement checks remain authoritative.
export const EN_REQUIRED_SUBSCRIPTION_CUTOVER = '2026-12-11T00:00:00.000Z'

export function requiresNewEnSubscription(user, hostname) {
  if (String(hostname || '').toLowerCase() !== 'app.vitaloop.today' || !user) return false
  const created = Date.parse(String(user.created_at || ''))
  return Number.isFinite(created) && created >= Date.parse(EN_REQUIRED_SUBSCRIPTION_CUTOVER)
}

export function hasVerifiedEnCabinetAccess(entitlements) {
  const status = String(entitlements?.billing_status || '').toLowerCase()
  return entitlements?.has_active_subscription === true
    && ['active', 'trialing'].includes(status)
    && ['essential', 'biohacker', 'nutritionist'].includes(entitlements?.plan_key)
}
