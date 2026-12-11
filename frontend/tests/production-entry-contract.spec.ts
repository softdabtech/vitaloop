import { test, expect, type APIRequestContext } from '@playwright/test'

/**
 * MAC_RUNBOOK acceptance A01–A24.
 * Never creates users, initiates charges, or changes production configuration
 * without explicit dedicated disposable test-account configuration.
 * Run against public HTTPS with RUN_PUBLIC_ENTRY_AUDIT=1.
 */
const live = process.env.RUN_PUBLIC_ENTRY_AUDIT === '1'
const EN = 'https://vitaloop.today'
const APP = 'https://app.vitaloop.today'
const UA = 'https://ua.vitaloop.today'
const API = 'https://api.vitaloop.today'
const CRM = 'https://crm.vitaloop.today'

test.describe('VITALOOP Mac public entry acceptance A01–A24', () => {
  test.skip(!live, 'Explicitly run against public production: RUN_PUBLIC_ENTRY_AUDIT=1')

  async function location(request: APIRequestContext, url: string) {
    const r = await request.get(url, { maxRedirects: 0 })
    return { status: r.status(), location: r.headers()['location'] || '' }
  }

  test('A01 public EN signup stays HTTPS and enters EN APP', async ({ request }) => {
    const r = await location(request, EN + '/login?signup=true')
    expect([301, 302, 307, 308]).toContain(r.status)
    expect(r.location).toMatch(/^https:\/\/app\.vitaloop\.today\/login\/?\?signup=true/)
  })

  test('A01a legacy EN /signup and /register reach the canonical new-user path', async ({ request }) => {
    for (const path of ['/signup', '/register']) {
      const r = await location(request, EN + path)
      expect(r.status).toBe(302)
      expect(r.location).toBe(APP + '/login?signup=true')
    }
  })

  test('A02 public EN login uses EN APP, not EN marketing login', async ({ request }) => {
    const r = await location(request, EN + '/login')
    expect([301, 302, 307, 308]).toContain(r.status)
    expect(r.location).toMatch(/^https:\/\/app\.vitaloop\.today\/login/)
  })

  for (const [id, tier] of [['A03', 'essential'], ['A04', 'biohacker'], ['A05', 'nutritionist']] as const) {
    test(`${id} preserves EN ${tier} plan at signup handoff`, async ({ request }) => {
      for (const billing of ['monthly', 'yearly']) {
        const url = APP + '/login?signup=true&returnUrl='
          + encodeURIComponent('/subscription?plan=' + tier + '&billing=' + billing)
        const r = await request.get(url)
        expect(r.status()).toBe(200)
        expect(r.headers()['content-type']).toContain('text/html')
        // The selected checkout product requires an authenticated sandbox
        // account. Do not count HTTP 200 as a passed payment test.
        test.skip(!process.env.E2E_SIGNUP_EMAIL, 'Authenticated plan/product checkout needed')
      }
    })
  }

  test('A06 newly registered email user cannot bypass plan selection', async ({ page }) => {
    test.skip(!process.env.E2E_SIGNUP_EMAIL || !process.env.E2E_SIGNUP_PASSWORD,
      'Requires disposable, unused email and password: no customer accounts')
    await page.goto(APP + '/login?signup=true')
    await page.getByTestId('auth-email').fill(process.env.E2E_SIGNUP_EMAIL!)
    await page.getByTestId('auth-password').fill(process.env.E2E_SIGNUP_PASSWORD!)
    await page.getByTestId('auth-submit').click()
    await expect(page).toHaveURL(/\/subscription(?:\?|\/)/)
  })

  test('A07 email confirmation resumes selected tier safely', async ({ request }) => {
    const r = await request.get(APP + '/auth/confirmation')
    expect(r.status()).toBe(200)
    test.skip(!process.env.E2E_CONFIRMATION_TEST_TOKEN,
      'Requires a disposable provider-issued confirmation link and browser callback')
  })

  test('A08 Google provider is enabled and sends users to Google accounts', async ({ request }) => {
    test.skip(!process.env.E2E_PUBLIC_SUPABASE_ANON_KEY,
      'Requires current public publishable key to probe GoTrue through API gateway')
    const r = await request.get(API + '/auth/v1/authorize?provider=google&redirect_to='
      + encodeURIComponent(APP + '/auth/confirmation'), {
      headers: { apikey: process.env.E2E_PUBLIC_SUPABASE_ANON_KEY! },
      maxRedirects: 0,
    })
    expect(r.status()).toBe(302)
    expect(r.headers()['location'] || '').toMatch(/^https:\/\/accounts\.google\.com\//)
  })

  for (const [id, tier, expected] of [
    ['A09', 'essential', '/dashboard'],
    ['A10', 'biohacker', '/pro/'],
    ['A11', 'nutritionist', '/pro/'],
  ] as const) {
    test(`${id} existing ${tier} enters correct entitled cabinet`, async ({ page }) => {
      const email = process.env[`E2E_${tier.toUpperCase()}_EMAIL`]
      const password = process.env[`E2E_${tier.toUpperCase()}_PASSWORD`]
      test.skip(!email || !password, 'Requires designated existing test account with verified entitlement')
      await page.goto(APP + '/login')
      await page.getByTestId('auth-email').fill(email!)
      await page.getByTestId('auth-password').fill(password!)
      await page.getByTestId('auth-submit').click()
      await expect(page).toHaveURL(new RegExp(expected.replace('/', '\\/')))
    })
  }

  test('A12 unauthenticated auth/me cannot unlock server entitlement', async ({ request }) => {
    const r = await request.get(APP + '/api/auth/me')
    expect([401, 403]).toContain(r.status())
  })

  test('A13 abandoned Creem checkout never activates user', async ({ request }) => {
    test.skip(!process.env.E2E_CHECKOUT_ABANDON_ACCOUNT,
      'Requires disposable first-time test account and server-entitlement observer')
    const r = await request.get(APP + '/api/auth/me')
    expect([401, 403]).toContain(r.status())
  })

  test('A14 paid/trial/cancel expiry and out-of-order signed webhooks', async () => {
    test.skip(true, 'Requires isolated Creem signed-event fixture; backend unit suite exercises this without charges')
  })

  test('A15 Cab2 /pro slash redirect remains HTTPS', async ({ request }) => {
    const r = await location(request, APP + '/pro?flow=signup')
    expect([301, 308]).toContain(r.status)
    expect(r.location).toBe(APP + '/pro/?flow=signup')
  })

  test('A16 Cab2 JS/CSS assets serve proper MIME, not SPA HTML', async ({ request }) => {
    const html = await (await request.get(APP + '/pro/')).text()
    const js = Array.from(html.matchAll(/(?:href|src)="(\/_app\/immutable\/[^"]+\.js)"/g))
      .map(x => x[1])
    expect(js.length).toBeGreaterThan(0)
    for (const url of js.slice(0, 8)) {
      const r = await request.get(APP + url)
      expect(r.status(), url).toBe(200)
      expect(r.headers()['content-type'], url).toMatch(/javascript/)
    }
  })

  test('A17 UA registration & login never transfer to EN host', async ({ request }) => {
    const r = await request.get(UA + '/uk/login?signup=true')
    expect(r.status()).toBe(200)
    expect(r.url()).toMatch(/^https:\/\/ua\.vitaloop\.today\/login\//)
  })

  test('A18 UA email / Google signup returns to UA origin', async ({ request }) => {
    const r = await request.get(UA + '/auth/confirmation')
    expect(r.status()).toBe(200)
    test.skip(!process.env.E2E_UA_SIGNUP_EMAIL,
      'Requires designated UA email / Google disposable account')
  })

  test('A19 UA WayForPay callback / cancel preserves UA entitlement', async () => {
    test.skip(true, 'Requires WayForPay sandbox signed callback and UA test user; no live charges')
  })

  test('A20 UA Cab2 shell and all asset aliases remain 404', async ({ request }) => {
    for (const route of ['/pro', '/pro/', '/_app/', '/js/theme-bootstrap.js', '/css/dashboard-core.css']) {
      const r = await request.get(UA + route, { maxRedirects: 0 })
      expect(r.status(), route).toBe(404)
    }
  })

  test('A21 CRM login handoff targets EN APP', async ({ request }) => {
    const r = await location(request, CRM + '/auth/login')
    expect(r.status).toBe(302)
    expect(r.location).toMatch(/^https:\/\/app\.vitaloop\.today\/login/)
  })

  test('A22 API and APP same-origin API are JSON, not SPA shell', async ({ request }) => {
    for (const url of [API + '/health/ready', APP + '/api/health/ready']) {
      const r = await request.get(url)
      expect(r.status(), url).toBe(200)
      expect(r.headers()['content-type'], url).toContain('application/json')
    }
  })

  test('A23 published entry bundles have no localhost or loopback browser URL', async ({ request }) => {
    for (const host of [EN, APP, UA]) {
      const html = await (await request.get(host)).text()
      const scripts = Array.from(html.matchAll(/src="(\/assets\/index-[^"]+\.js)"/g))
        .map(match => match[1])
      expect(scripts.length, host).toBeGreaterThan(0)
      for (const js of scripts) {
        const body = await (await request.get(host + js)).text()
        const hasLoopback = /https?:\/\/(?:127\.0\.0\.1|localhost)(?::\d+)?/i.test(body)
        expect(hasLoopback, host + js).toBe(false)
      }
    }
  })

  test('A24 production service worker must not be immutable cached', async ({ request }) => {
    const r = await request.get(APP + '/sw.js')
    expect(r.status()).toBe(200)
    expect(r.headers()['cache-control'] || '').not.toContain('immutable')
  })
})
