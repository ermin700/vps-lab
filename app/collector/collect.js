// Collector: one run = one source (permits, dockets, filings...).
// Opens the source page in headless Chromium (Playwright), pulls the records,
// and writes a JSON batch file for the Python processor.
//
// Usage:  node collector/collect.js <source>
//
// Environment (set in /etc/vps-lab/app.env on the server):
//   BASE_URL      where the source pages live. Lab: http://127.0.0.1:8765 (synthetic fixtures)
//   DATA_DIR      data folder (batches go to DATA_DIR/incoming)
//   SESSION_FILE  saved login session (Playwright storageState) for sources with needsLogin
//   CHROMIUM_PATH optional: use a system Chrome instead of Playwright's own
//
// Exit codes: 0 ok, 1 error, 3 = login session missing/expired (a human must run refresh-session)

const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');

const EXIT_SESSION_EXPIRED = 3;
const APP_ROOT = path.resolve(__dirname, '..');
const DATA_DIR = process.env.DATA_DIR || path.join(APP_ROOT, 'data');
const BASE_URL = (process.env.BASE_URL || 'http://127.0.0.1:8765').replace(/\/$/, '');
const SESSION_FILE = process.env.SESSION_FILE || path.join(DATA_DIR, 'session', 'storage-state.json');
const SOURCES = JSON.parse(fs.readFileSync(path.join(__dirname, 'sources.json'), 'utf8'));

class SessionExpired extends Error {}

async function main() {
  const name = process.argv[2];
  const src = SOURCES[name];
  if (!name || !src || name.startsWith('_')) {
    throw new Error(`unknown source "${name}". Known: ${Object.keys(SOURCES).filter(k => !k.startsWith('_')).join(', ')}`);
  }

  const contextOptions = {};
  if (src.needsLogin) {
    if (!fs.existsSync(SESSION_FILE)) throw new SessionExpired(`no saved session at ${SESSION_FILE}`);
    contextOptions.storageState = SESSION_FILE; // cookies/localStorage from the last manual login
  }

  const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROMIUM_PATH || undefined });
  try {
    const context = await browser.newContext(contextOptions);
    const page = await context.newPage();
    await page.goto(BASE_URL + src.path, { timeout: 30000 });

    // Sites usually bounce you to a login form when the session is gone. Detect it, don't guess.
    if (src.needsLogin && (await page.locator('#login-required, form#login').count()) > 0) {
      throw new SessionExpired('site asked for a login - saved session has expired');
    }

    const items = await page.$$eval('.record', (rows) =>
      rows.map((r) => ({
        id: r.dataset.id,
        title: r.querySelector('.title').textContent.trim(),
        date: r.querySelector('.date').textContent.trim(),
      }))
    );
    if (items.length === 0) throw new Error(`no records found on ${BASE_URL + src.path} (did the page layout change?)`);

    const collectedAt = new Date().toISOString();
    const batch = { source: name, collected_at: collectedAt, url: BASE_URL + src.path, items };

    const incoming = path.join(DATA_DIR, 'incoming');
    fs.mkdirSync(incoming, { recursive: true });
    const file = `batch-${name}-${collectedAt.replace(/[:.]/g, '-')}.json`;
    const tmp = path.join(incoming, '.' + file + '.tmp');
    fs.writeFileSync(tmp, JSON.stringify(batch, null, 2));
    fs.renameSync(tmp, path.join(incoming, file)); // atomic: processor never sees half a file

    console.log(`collector[${name}]: wrote ${items.length} records to ${file}`);
  } finally {
    await browser.close();
  }
}

main().catch((err) => {
  if (err instanceof SessionExpired) {
    console.error(`collector: SESSION EXPIRED - ${err.message}. Run refresh-session.`);
    process.exit(EXIT_SESSION_EXPIRED);
  }
  console.error('collector: FAILED -', err.message);
  process.exit(1);
});
