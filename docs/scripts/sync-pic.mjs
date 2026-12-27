import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const docsDir = path.resolve(__dirname, '..')
const srcDir = path.resolve(docsDir, '..', 'pic')
const destDir = path.resolve(docsDir, 'public', 'pic')
const iconSrcDir = path.resolve(docsDir, '..', 'icon')
const iconDestDir = path.resolve(docsDir, 'public', 'icon')

if (fs.existsSync(srcDir)) {
  fs.rmSync(destDir, { recursive: true, force: true })
  fs.mkdirSync(destDir, { recursive: true })
  fs.cpSync(srcDir, destDir, { recursive: true })
  console.log('[sync-pic] synced pic/ -> docs/public/pic/')
} else {
  console.log('[sync-pic] source directory not found, skipping:', srcDir)
}

if (fs.existsSync(iconSrcDir)) {
  fs.rmSync(iconDestDir, { recursive: true, force: true })
  fs.mkdirSync(iconDestDir, { recursive: true })
  fs.cpSync(iconSrcDir, iconDestDir, { recursive: true })
  console.log('[sync-pic] synced icon/ -> docs/public/icon/')
}
