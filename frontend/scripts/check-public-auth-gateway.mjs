// The actual browser Auth endpoint is api.vitaloop.today. A successful Vite
// build alone cannot prove that the GitHub secret belongs to Mac Supabase.
// This preflight is read-only and never prints the publishable key.
const key = String(process.env.VITE_SUPABASE_ANON_KEY || '').trim()
if (!key || !(key.startsWith('sb_publishable_') || key.startsWith('eyJ'))) {
  console.error('MAC_AUTH_GATEWAY_FAIL: missing or malformed publishable key')
  process.exit(1)
}

// Log only a short one-way fingerprint of the public key (never its value).
// Compare with the fingerprint of SUPABASE_PUBLISHABLE_KEY in protected Mac env.
const { createHash } = await import('node:crypto')
const fingerprint = createHash('sha256').update(key, 'utf8').digest('hex').slice(0, 16)
console.log('MAC_AUTH_KEY_DIAGNOSTIC kind=' + (key.startsWith('sb_publishable_') ? 'publishable' : 'jwt') + ' chars=' + key.length + ' sha256prefix=' + fingerprint)

const endpoint = 'https://api.vitaloop.today/auth/v1/settings'
try {
  const response = await fetch(endpoint, {
    method: 'GET',
    headers: { apikey: key, accept: 'application/json' },
    signal: AbortSignal.timeout(12000),
    redirect: 'error',
  })
  const mime = response.headers.get('content-type') || ''
  if (response.status !== 200 || !mime.includes('application/json')) {
    console.error('MAC_AUTH_GATEWAY_FAIL: status=' + response.status + ' json=' + mime.includes('application/json'))
    process.exit(1)
  }
  const settings = await response.json()
  if (!settings || typeof settings !== 'object' || Array.isArray(settings)) {
    console.error('MAC_AUTH_GATEWAY_FAIL: invalid GoTrue settings response')
    process.exit(1)
  }
  console.log('MAC_AUTH_GATEWAY_PASS: public key accepted by live Mac Auth gateway')
} catch (error) {
  console.error('MAC_AUTH_GATEWAY_FAIL: unreachable or invalid response (' + (error?.name || 'Error') + ')')
  process.exit(1)
}
