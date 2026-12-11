#!/usr/bin/env node
// A release-time check of compiled Cab1 assets. Never prints supplied API keys.
// This is NOT called for PR preview builds, which intentionally use inert keys.
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { resolve, join } from 'node:path'

const CLOUD_PROD = 'https://bfjxkzydonhwmafnyktt.supabase.co'
const FORBIDDEN_STAGING_REF = 'dcmnnqlrcmhgmhqznpet'
const dist = resolve(process.argv[2] ?? 'dist')
const url = (process.env.VITE_SUPABASE_URL ?? '').trim()
const publishable = (process.env.VITE_SUPABASE_ANON_KEY ?? '').trim()

function deny(reason) {
  console.error('Production frontend artifact DENY:', reason)
  process.exit(1)
}

if (url !== CLOUD_PROD) deny('build URL does not target the approved Cloud PROD project')
if (!publishable.startsWith('sb_publishable_') || publishable.length < 30) {
  deny('build must use a modern public publishable key, never a legacy JWT')
}

const files = []
function collect(dir) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) collect(path)
    else if (entry.isFile() && /\.(js|mjs|html)$/.test(entry.name) && statSync(path).size < 20_000_000) {
      files.push(path)
    }
  }
}
try { collect(dist) } catch { deny('compiled frontend directory could not be read') }
if (files.length === 0) deny('no compiled frontend assets found')

let cloudUrlSeen = false
for (const path of files) {
  const asset = readFileSync(path, 'utf8')
  if (asset.includes(CLOUD_PROD)) cloudUrlSeen = true
  if (asset.includes(FORBIDDEN_STAGING_REF)) deny('staging project reference found in compiled assets')
  if (/sb_secret_[A-Za-z0-9_-]{10,}/.test(asset)) deny('server-side secret API key found in browser assets')
  if (/eyJ[A-Za-z0-9_-]{16,}\.eyJ[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{15,}/.test(asset)) {
    deny('legacy JWT token found embedded in browser assets')
  }
}
if (!cloudUrlSeen) deny('Cloud PROD URL absent from compiled assets')
console.log('Production frontend artifact PASS (Cloud PROD target, no staging/server secrets; no keys printed)')
