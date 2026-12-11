// refresh-session: the "no developer needed" routine for a login-protected source.
//
// Run it on YOUR computer (not the server). A normal browser window opens on the login page.
// You sign in and solve any CAPTCHA yourself. As soon as the logged-in page loads, the
// session is saved to a file, the window closes, and you upload that file to the server.
//
// Usage:
//   node collector/refresh-session.js                 # opens LOGIN_URL, saves ./storage-state.json
//   LOGIN_URL=http://127.0.0.1:8765/login.html node collector/refresh-session.js
//
// For automated tests only (synthetic fixture site, never a real site):
//   node collector/refresh-session.js --test-login testuser testpass

const { chromium } = require('playwright');

const LOGIN_URL = process.env.LOGIN_URL || 'http://127.0.0.1:8765/login.html';
const SUCCESS_SELECTOR = process.env.SUCCESS_SELECTOR || '#records';   // something only a logged-in page has
const OUT = process.env.OUT || 'storage-state.json';
const testLogin = process.argv[2] === '--test-login';

(async () => {
  const browser = await chromium.launch({
    headless: testLogin,
    executablePath: process.env.CHROMIUM_PATH || undefined,
  });
  const context = await browser.newContext();
  const page = await context.newPage();
  await page.goto(LOGIN_URL);

  if (testLogin) {
    await page.fill('#user', process.argv[3]);
    await page.fill('#pass', process.argv[4]);
    await page.click('button[type=submit]');
  } else {
    console.log('Sign in in the browser window (solve any CAPTCHA). Waiting up to 5 minutes...');
  }

  await page.waitForSelector(SUCCESS_SELECTOR, { timeout: 5 * 60 * 1000 });
  await context.storageState({ path: OUT });   // cookies + localStorage = the session
  await browser.close();
  console.log(`Saved session to ${OUT}`);
  if (!testLogin) {
    console.log('Next: upload it to the server, e.g.');
    console.log(`  scp ${OUT} deploy@<server>:/tmp/storage-state.json && ssh deploy@<server> sudo /opt/vps-lab/bin/install-session.sh /tmp/storage-state.json`);
  }
})().catch((e) => { console.error('refresh-session failed:', e.message); process.exit(1); });
