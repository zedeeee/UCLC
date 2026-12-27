import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const docsDir = path.resolve(__dirname, '..')
const srcDir = path.resolve(docsDir, '..', 'pic')
const destDir = path.resolve(docsDir, 'public', 'pic')

if (!fs.existsSync(srcDir)) {
  console.log('[sync-pic] source directory not found, skipping:', srcDir)
  process.exit(0)
}

fs.rmSync(destDir, { recursive: true, force: true })
fs.mkdirSync(destDir, { recursive: true })
fs.cpSync(srcDir, destDir, { recursive: true })
console.log('[sync-pic] synced pic/ -> docs/public/pic/')
