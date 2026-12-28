#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CAPTURE_URL="${CAPTURE_URL:-}"
CAPTURE_DIR="${CAPTURE_DIR:-}"
RUNTIME_DIR="${RUNTIME_DIR:-/home/runner/work/_temp/omgithub-runtime}"
PLAYWRIGHT_HOME="${HOME}/.local/share/omgithub-playwright"

run() { /usr/bin/time -p "$@"; }
fail() { printf 'capture.sh: %s\n' "$*" >&2; exit 1; }

[[ -n "$CAPTURE_URL" ]] || fail 'CAPTURE_URL is required.'
[[ -n "$CAPTURE_DIR" ]] || fail 'CAPTURE_DIR is required.'
[[ "$CAPTURE_URL" =~ ^https?:// ]] || fail 'CAPTURE_URL must be an HTTP(S) URL.'
[[ -f "$PLAYWRIGHT_HOME/linux.json" || -f "$PLAYWRIGHT_HOME/metal.json" ]] || { printf 'Browser configuration is not installed at %s.\n' "$PLAYWRIGHT_HOME" >&2; exit 75; }

run mkdir -p "$CAPTURE_DIR"
if [[ "$(uname -s)" == Linux ]]; then
  [[ -f "$PLAYWRIGHT_HOME/linux.json" ]] || { printf 'Linux browser configuration is missing.\n' >&2; exit 75; }
  if [[ -f "$PLAYWRIGHT_HOME/display" ]]; then
    export DISPLAY="${DISPLAY:-:$(run cat "$PLAYWRIGHT_HOME/display") }"
    DISPLAY="${DISPLAY% }"
  fi
fi
export CAPTURE_URL CAPTURE_DIR PROJECT_DIR RUNTIME_DIR PLAYWRIGHT_HOME

run node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { readFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'

const output = process.env.CAPTURE_DIR
const target = process.env.CAPTURE_URL
const runtime = process.env.PLAYWRIGHT_HOME
let browser
let exitCode = 1
const transient = (error) => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 })
const defect = (message) => Object.assign(new Error(message), { exitCode: 1 })

try {
  const require = createRequire(join(runtime, 'package.json'))
  const { chromium } = require('playwright')
  const configPath = join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json')
  const config = JSON.parse(readFileSync(configPath, 'utf8'))
  mkdirSync(output, { recursive: true })

  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 })
  } catch (error) {
    throw transient(`Could not launch capture browser: ${error.message}`)
  }

  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 })
  page.setDefaultTimeout(30000)
  const failures = []
  let destination
  try { destination = new URL(target) } catch { throw defect(`Invalid CAPTURE_URL: ${target}`) }
  page.on('pageerror', error => failures.push(`Page error: ${error.message}`))
  page.on('response', response => {
    try {
      if (response.status() >= 400 && new URL(response.url()).origin === destination.origin) {
        failures.push(`HTTP ${response.status()}: ${response.url()}`)
      }
    } catch { /* Ignore non-HTTP browser-internal responses. */ }
  })

  try {
    const response = await page.goto(target, { waitUntil: 'load', timeout: 45000 })
    if (!response) throw transient('Navigation completed without an HTTP response.')
    if (!response.ok()) {
      const status = response.status()
      throw Object.assign(new Error(`Preview returned HTTP ${status}: ${target}`), {
        exitCode: status === 408 || status === 429 || status >= 500 ? 75 : 1,
      })
    }
  } catch (error) {
    if (error.exitCode) throw error
    throw transient(`Browser navigation failed: ${error.message}`)
  }

  const readySelector = process.env.CAPTURE_READY_SELECTOR || 'body'
  try {
    await page.locator(readySelector).waitFor({ state: 'visible', timeout: 30000 })
    await page.waitForFunction(() => document.fonts.status === 'loaded', { timeout: 15000 })
    await page.waitForFunction(() => {
      const body = document.body
      if (!body || body.getBoundingClientRect().width <= 0 || body.getBoundingClientRect().height <= 0) return false
      return Boolean(body.innerText.trim() || [...body.querySelectorAll('canvas, img, video, svg, iframe')].some(el => {
        const rect = el.getBoundingClientRect()
        return rect.width > 0 && rect.height > 0
      }))
    }, { timeout: 15000 })
  } catch (error) {
    throw defect(`Rendered content did not become ready (${readySelector}): ${error.message}`)
  }

  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    await page.setViewportSize({ width, height })
    await page.waitForTimeout(300)
    try {
      await page.screenshot({ path: join(output, `final-${name}.png`), fullPage: true, timeout: 30000 })
    } catch (error) {
      if (!browser.isConnected() || error.name === 'TimeoutError') throw transient(`Screenshot ${name} failed: ${error.message}`)
      throw defect(`Screenshot ${name} failed: ${error.message}`)
    }
    console.log(`Saved ${name} screenshot: ${join(output, `final-${name}.png`)}`)
  }

  if (failures.length) throw defect(`Page reported rendering/resource errors: ${failures.join('; ')}`)
  exitCode = 0
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await browser.close() }
    catch (error) {
      console.error(`Could not close capture browser cleanly: ${error.message}`)
      if (exitCode === 0) exitCode = 75
    }
  }
}
process.exitCode = exitCode
NODE
