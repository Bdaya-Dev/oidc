// Web screenshots for the screenshot workflow: drives the built example app in
// Chromium (Playwright) through the sign-in against tool/screenshot_idp.dart.
//
//   NODE_PATH=<dir with playwright> node tool/web_screenshots.cjs \
//     <app origin, e.g. http://127.0.0.1:22433> <output dir>
//
// Flutter web paints to a canvas, so the app is driven through its semantics
// tree, which the first click on the "enable accessibility" placeholder turns
// on.
const { chromium } = require('playwright');
const fs = require('fs');

const [origin, outDir] = process.argv.slice(2);
if (!origin || !outDir) {
  console.error('usage: web_screenshots.cjs <origin> <outDir>');
  process.exit(64);
}
fs.mkdirSync(outDir, { recursive: true });

(async () => {
  const browser = await chromium.launch();
  const context = await browser.newContext({
    viewport: { width: 1100, height: 760 },
    deviceScaleFactor: 1,
    // A runner with a POSIX locale reports "en-US@posix", which Intl.Locale
    // rejects; Flutter 3.47 then throws before drawing the first frame.
    locale: 'en-US',
  });
  const page = await context.newPage();
  page.on('console', (m) => console.log('[app]', m.text()));
  page.on('pageerror', (e) => console.log('[app error]', e.stack || e.message));
  await page.goto(origin, { waitUntil: 'load' });
  await page
    .locator('flt-semantics-placeholder')
    .evaluate((el) => el.click(), undefined, { timeout: 60000 });
  const button = (name) => page.getByRole('button', { name });

  await button('Go to Auth Page').click({ timeout: 60000 });
  await button('Start Auth code flow').waitFor({ timeout: 30000 });
  await page.waitForTimeout(800);
  await page.screenshot({ path: `${outDir}/sign-in.png` });

  // The sign-in opens the provider in a new tab.
  const [popup] = await Promise.all([
    context.waitForEvent('page', { timeout: 30000 }),
    button('Start Auth code flow').click(),
  ]);
  await popup.waitForLoadState('load');
  const signIn = popup.getByRole('button', { name: 'Continue as Demo User' });
  await signIn.waitFor({ timeout: 30000 });
  await popup.screenshot({ path: `${outDir}/provider-page.png` });
  await signIn.click();

  await page.getByText('Protected Area').first().waitFor({ timeout: 90000 });
  await page.getByText('Demo User').first().waitFor({ timeout: 30000 });
  // The "returned user id" message bar covers the bottom of the page.
  const bar = page.getByText('returned user id').first();
  await bar.waitFor({ state: 'attached', timeout: 30000 });
  await bar.waitFor({ state: 'detached', timeout: 30000 });
  await page.waitForTimeout(500);
  await page.screenshot({ path: `${outDir}/signed-in.png` });

  await browser.close();
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
