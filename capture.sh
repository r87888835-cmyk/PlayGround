#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
export PROJECT_DIR
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory.}"

run() { /usr/bin/time -p "$@"; }
run mkdir -p "$CAPTURE_DIR"

run node --input-type=module <<'JS'
import { createRequire } from 'node:module';
import { mkdirSync } from 'node:fs';
import { resolve, relative, join } from 'node:path';

const runtime = join(process.env.HOME, '.local/share/omgithub-playwright');
const require = createRequire(join(runtime, 'package.json'));
const { chromium } = require('playwright');
const config = JSON.parse(await (await import('node:fs/promises')).readFile(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'));
const url = process.env.CAPTURE_URL;
const output = resolve(process.env.CAPTURE_DIR);
const project = resolve(process.env.PROJECT_DIR || process.cwd());
let browser;
const fail = (message, code = 1) => { const error = new Error(message); error.exitCode = code; throw error; };
try {
  let parsed;
  try { parsed = new URL(url); } catch { fail(`CAPTURE_URL is not a valid absolute URL: ${url}`); }
  if (!['http:', 'https:'].includes(parsed.protocol)) fail('CAPTURE_URL must use HTTP or HTTPS.');
  const rel = relative(project, output);
  if (rel === '' || (!rel.startsWith(`..${process.platform === 'win32' ? '\\' : '/'}`) && rel !== '..')) {
    fail(`CAPTURE_DIR must be outside the project source tree: ${output}`);
  }
  mkdirSync(output, { recursive: true });
  const linuxDisplay = process.platform === 'linux'
    ? (await (await import('node:fs/promises')).readFile(join(runtime, 'display'), 'utf8')).trim()
    : '';
  if (linuxDisplay) process.env.DISPLAY ||= `:${linuxDisplay}`;
  try {
    browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 });
  } catch (error) {
    console.error(`Browser launch failed: ${error.message}`);
    fail('Browser infrastructure unavailable.', 75);
  }
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1 });
  page.setDefaultTimeout(30000);
  let response;
  try {
    response = await page.goto(url, { waitUntil: 'load', timeout: 45000 });
  } catch (error) {
    console.error(`Navigation failed: ${error.message}`);
    fail('Preview navigation/browser infrastructure failed.', 75);
  }
  if (!response) fail('Navigation returned no HTTP response.', 75);
  if (!response.ok()) {
    const status = response.status();
    console.error(`Preview returned HTTP ${status}: ${url}`);
    fail(`Preview did not render successfully (HTTP ${status}).`, [408, 425, 429, 500, 502, 503, 504].includes(status) ? 75 : 1);
  }
  try {
    await page.locator('#game').waitFor({ state: 'visible', timeout: 20000 });
    await page.waitForFunction(() => {
      const canvas = document.querySelector('#scene');
      const bounds = canvas?.getBoundingClientRect();
      return !!canvas && !!bounds && bounds.width > 0 && bounds.height > 0 && document.fonts.status === 'loaded' && document.body.innerText.includes('STARK INDUSTRIES');
    }, { timeout: 20000 });
  } catch (error) {
    console.error(`Rendered-content check failed: ${error.message}`);
    fail('The page loaded but the expected visible game content did not render.', 1);
  }
  const gameErrors = [];
  page.on('pageerror', error => gameErrors.push(error.message));
  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    try {
      await page.setViewportSize({ width, height });
      await page.waitForTimeout(500);
      await page.screenshot({ path: join(output, `final-${name}.png`), fullPage: false, timeout: 30000 });
      console.log(`Captured ${name} ${width}x${height}: ${join(output, `final-${name}.png`)}`);
    } catch (error) {
      console.error(`Screenshot failed: ${error.message}`);
      fail('Browser screenshot infrastructure failed.', error.name === 'TimeoutError' || !browser.isConnected() ? 75 : 1);
    }
  }
  if (gameErrors.length) fail(`The game raised browser errors: ${gameErrors.join('; ')}`, 1);
} catch (error) {
  console.error(error.message || error);
  process.exitCode = error.exitCode || 1;
} finally {
  if (browser) {
    try { await browser.close(); }
    catch (error) { console.error(`Browser close failed: ${error.message}`); process.exitCode ||= 75; }
  }
}
JS
