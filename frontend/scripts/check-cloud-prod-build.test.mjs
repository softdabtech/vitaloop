import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawnSync } from 'node:child_process'

const checkScript = resolve('scripts/check-cloud-prod-build.mjs')
const cloud = 'https://bfjxkzydonhwmafnyktt.supabase.co'
const staging = 'https://dcmnnqlrcmhgmhqznpet.supabase.co'
const key = 'sb_publishable_' + 'A'.repeat(34)

function run(asset, envOverrides = {}) {
  const root = mkdtempSync(join(tmpdir(), 'cloud-prod-asset-test-'))
  try {
    mkdirSync(join(root, 'assets'))
    writeFileSync(join(root, 'assets', 'bundle.js'), asset)
    return spawnSync(process.execPath, [checkScript, root], {
      env: { ...process.env, VITE_SUPABASE_URL: cloud, VITE_SUPABASE_ANON_KEY: key, ...envOverrides },
      encoding: 'utf8',
    })
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test('accepts a valid Cloud PROD frontend asset', () => {
  const res = run('const supabaseUrl = "' + cloud + '"')
  assert.equal(res.status, 0, res.stderr)
  assert.match(res.stdout, /PASS/)
})

test('rejects built-in staging project reference', () => {
  const res = run('const urls = ["' + cloud + '", "' + staging + '"]')
  assert.equal(res.status, 1)
  assert.match(res.stderr, /staging/)
})

test('rejects non-production build URL', () => {
  const res = run('const url = "' + cloud + '"', { VITE_SUPABASE_URL: staging })
  assert.equal(res.status, 1)
})

test('rejects legacy JWT key configuration', () => {
  const res = run('const url = "' + cloud + '"', { VITE_SUPABASE_ANON_KEY: 'eyJfakeLegacyHeader' })
  assert.equal(res.status, 1)
})

test('rejects embedded server-side secret API keys', () => {
  const res = run('const url = "' + cloud + '";const leaked = "sb_secret_' + 'B'.repeat(35) + '"')
  assert.equal(res.status, 1)
  assert.doesNotMatch(res.stderr, /sb_secret_B/)
})

test('rejects missing target Cloud URL even with valid env vars', () => {
  const res = run('const url = "https://example.invalid"')
  assert.equal(res.status, 1)
})
