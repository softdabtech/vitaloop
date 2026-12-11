import { copyFileSync, existsSync } from 'node:fs'
import { resolve } from 'node:path'

// VitePWA builds sw.js. Every PROD release must publish its versioned
// no-cache alias as part of the build, not through manual Docker commands.
const source = resolve('dist/sw.js')
const target = resolve('dist/sw-signupfix-20261211.js')
if (!existsSync(source)) {
  throw new Error('Service worker build artifact dist/sw.js is missing')
}
copyFileSync(source, target)
console.log('Versioned signup-fix service worker emitted')
