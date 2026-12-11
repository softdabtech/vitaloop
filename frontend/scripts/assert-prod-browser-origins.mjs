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
    if (literalLoopback.test(body)) hits.push(relative(root, path))
  }
}

scan(root)
if (hits.length) {
  console.error('FAIL: public browser artifacts contain localhost URLs:', hits.join(', '))
  process.exit(1)
}
console.log('PASS: compiled EN/Cab1 frontend contains no loopback origin')
