import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'

const root = resolve('dist')
const hits = []
const literalLoopback = /https?:\/\/(?:127\.0\.0\.1|localhost)(?::\d+)?(?=[/'"\s?#]|$)/gi

function scan(dir) {
  for (const item of readdirSync(dir)) {
    const path = join(dir, item)
    if (statSync(path).isDirectory()) {
      scan(path)
      continue
    }
    if (!/\.(?:js|css|html|json|xml|txt)$/i.test(item)) continue
    const body = readFileSync(path, 'utf8')
    literalLoopback.lastIndex = 0
    // Two third-party SDK defaults are unreachable browser fallbacks:
    // Axios' window.location.href || "http://localhost" and GoTrue's
    // "http://localhost:9999" beside "supabase.auth.token". They are not
    // VITALOOP host configuration. Reject every other literal localhost URL.
    for (const match of body.matchAll(literalLoopback)) {
      const literal = match[0]
      const context = body.slice(Math.max(0, match.index - 130), match.index + 180)
      const axiosFallback = item.startsWith('vendor-http-')
        && literal === 'http://localhost'
        && context.includes('window.location.href||"http://localhost"')
      const authSdkDefault = item.startsWith('lib-api-')
        && literal === 'http://localhost:9999'
        && context.includes('supabase.auth.token')
      if (!axiosFallback && !authSdkDefault) hits.push(relative(root, path))
    }
  }
}

scan(root)
if (hits.length) {
  console.error('FAIL: public browser artifacts contain localhost URLs:', hits.join(', '))
  process.exit(1)
}
console.log('PASS: compiled EN/Cab1 frontend contains no loopback origin')
