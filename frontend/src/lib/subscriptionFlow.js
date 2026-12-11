export const SUBSCRIPTION_PLAN_IDS = {
  FREE: 'free',
  PERSONAL: 'biohacker',
  PRACTITIONER: 'nutritionist',
  ESSENTIAL: 'essential',
  BIOHACKER: 'biohacker',
  NUTRITIONIST: 'nutritionist',
}

function normalizePlanName(planName) {
  const raw = String(planName || '').toLowerCase().trim()

  if (!raw) return SUBSCRIPTION_PLAN_IDS.FREE
  if (['nutritionist', 'practitioner', 'practitioner_premium', 'enterprise', 'pro', 'pro_premium'].includes(raw)) {
    return SUBSCRIPTION_PLAN_IDS.PRACTITIONER
  }
  if (['biohacker', 'personal', 'personal_pro', 'premium', 'active', 'trialing'].includes(raw)) {
    return SUBSCRIPTION_PLAN_IDS.PERSONAL
  }

  if (raw === 'essential') return SUBSCRIPTION_PLAN_IDS.ESSENTIAL
  return SUBSCRIPTION_PLAN_IDS.FREE
}

export function buildSubscriptionPath({ planId = null, billingCycle = 'monthly' } = {}) {
  const params = new URLSearchParams()

  if (planId) {
    params.set('plan', planId)
  }

  if (billingCycle) {
    params.set('billing', billingCycle)
  }

  const query = params.toString()
  return query ? `/subscription?${query}` : '/subscription'
}

export function buildSignupPath({ returnUrl } = {}) {
  const params = new URLSearchParams({ signup: 'true' })

  if (returnUrl) {
    params.set('returnUrl', returnUrl)
  }

  return `/login?${params.toString()}`
}

export function buildSignupRedirect({ planId = null, billingCycle = 'monthly' } = {}) {
  return buildSignupPath({ returnUrl: buildSubscriptionPath({ planId, billingCycle }) })
}

export function getCabinetUpgradeTarget(planName, isPremium = false, isUk = false) {
  const normalizedPlan = normalizePlanName(planName)

  if (normalizedPlan === SUBSCRIPTION_PLAN_IDS.PRACTITIONER) {
    return null
  }

  if (normalizedPlan === SUBSCRIPTION_PLAN_IDS.PERSONAL || isPremium) {
    return {
      planId: SUBSCRIPTION_PLAN_IDS.PRACTITIONER,
      label: isUk ? 'Перейти на Nutritionist' : 'Upgrade to Nutritionist',
    }
  }

  return {
    planId: SUBSCRIPTION_PLAN_IDS.PERSONAL,
    label: isUk ? 'Перейти на Biohacker' : 'Upgrade to Biohacker',
  }
}

/** Keep new signups on plan selection, rejecting arbitrary post-auth return URLs. */
export function buildNewSignupDestination(returnUrl = null) {
  const fallback = '/subscription?source=signup'
  if (typeof returnUrl !== 'string' || !returnUrl.startsWith('/') || returnUrl.startsWith('//')) return fallback
  try {
    const target = new URL(returnUrl, 'https://vitaloop.today')
    if (target.pathname !== '/subscription') return fallback
    const selectedPlan = target.searchParams.get('plan')
    const cycle = target.searchParams.get('billing')
    const params = new URLSearchParams({ source: 'signup' })
    if (['essential', 'biohacker', 'nutritionist'].includes(selectedPlan)) params.set('plan', selectedPlan)
    if (['monthly', 'yearly'].includes(cycle)) params.set('billing', cycle)
    return `/subscription?${params.toString()}`
  } catch {
    return fallback
  }
}
