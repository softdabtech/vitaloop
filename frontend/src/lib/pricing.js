// Live Creem catalog, verified 2026-12-10. Existing legacy exports are
// retained as aliases only so other modules do not crash on older links.
export const PRICING_PLAN_IDS = {
  FREE: 'free',
  ESSENTIAL: 'essential',
  BIOHACKER: 'biohacker',
  NUTRITIONIST: 'nutritionist',
  PERSONAL: 'biohacker',
  PRACTITIONER: 'nutritionist',
}

export const LANDING_PRICING_PLANS = [
  {
    id: 'free', name: 'Free', monthly: '$0', yearly: '$0',
    period: '', desc: 'Try VITALOOP with one initial lab upload.',
    cta: 'Start Free', badge: null, dark: false,
    features: [
      { text: '1 starter lab upload', ok: true },
      { text: 'Basic summary', ok: true },
      { text: 'Longitudinal tracking', ok: false },
    ],
  },
  {
    id: 'essential', name: 'Essential', monthly: '$4.99', yearly: '$49',
    period: '/mo', desc: 'AI-powered lab interpretation, 3 uploads/month, 1 profile.',
    cta: 'Choose Essential', badge: null, dark: false,
    features: [
      { text: '3 uploads/month', ok: true },
      { text: 'One profile', ok: true },
      { text: 'Basic Clinical Engine', ok: true },
    ],
  },
  {
    id: 'biohacker', name: 'Biohacker', monthly: '$19.90', yearly: '$199',
    period: '/mo', desc: 'Full Clinical Engine, unlimited uploads, trends and PDF reports.',
    cta: 'Choose Biohacker', badge: 'MOST POPULAR', dark: false, featured: true,
    features: [
      { text: 'Unlimited lab uploads', ok: true },
      { text: 'Longitudinal biomarker trends', ok: true },
      { text: 'Evidence-aware reports and plans', ok: true },
    ],
  },
  {
    id: 'nutritionist', name: 'Nutritionist', monthly: '$49.90', yearly: '$499',
    period: '/mo', desc: 'Full clinical suite with up to 10 client profiles.',
    cta: 'Choose Nutritionist', badge: 'FOR PROFESSIONALS', dark: false,
    features: [
      { text: 'Full Clinical Engine', ok: true },
      { text: 'Up to 10 client profiles', ok: true },
      { text: 'Practitioner workspace', ok: true },
    ],
  },
]

// Compatibility aliases, not a purchasable Premium tier.
export const CLIENT_PREMIUM_PLAN = LANDING_PRICING_PLANS.find((plan) => plan.id === 'biohacker')
export const PREMIUM_MONTHLY_PRICE = 19.90
export const PREMIUM_PRICE_LABEL = 'see subscription plans'
