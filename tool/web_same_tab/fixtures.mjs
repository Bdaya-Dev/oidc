// What the tests of this folder share: the app, its provider, and the way to
// sign in.
import { test as base, expect } from '@playwright/test';

import { startApp, startProvider, subject } from './servers.mjs';

export { expect, subject };

export const test = base.extend({
  redirectPage: ['', { option: true }],
  appHeaders: [{}, { option: true }],
  providerOptions: [{}, { option: true }],
  provider: async ({ providerOptions }, use) => {
    const provider = await startProvider(providerOptions);
    await use(provider);
    await provider.close();
  },
  app: async ({ provider, redirectPage, appHeaders }, use) => {
    const app = await startApp({
      redirectPage: new URL(redirectPage, import.meta.url),
      issuer: provider.origin,
      headers: appHeaders,
    });
    await use(app);
    await app.close();
  },
});

export const body = (page) => page.locator('body');

/** Waits for a started app, and for who it says is signed in ('' is nobody). */
export async function expectApp(page, user) {
  await expect(body(page)).toHaveAttribute('data-ready', 'true');
  await expect(body(page)).toHaveAttribute('data-user', user);
}

/** The page of the app the person was on when they left. */
export const startPage = (app) => `${app.origin}/?page=account`;

/** The same page of an app that signs in in a new tab. */
export const newTabStartPage = (app) => `${startPage(app)}&mode=newPage`;

export async function openSignIn(page, app) {
  await page.goto(startPage(app));
  await expectApp(page, '');
  await page.click('#login');
  await expect(page.locator('#approve')).toBeVisible();
}

export async function signIn(page, app) {
  await openSignIn(page, app);
  await page.click('#approve');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, subject);
}
