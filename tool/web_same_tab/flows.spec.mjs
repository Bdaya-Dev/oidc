// Sign-in and sign-out in one browser tab: the page is left for the provider
// and the app starts again on the way back, which no in-app test survives.
import {
  body,
  expect,
  expectApp,
  openSignIn,
  signIn,
  startPage,
  subject,
  test,
} from './fixtures.mjs';

/** Every entry of both web storages, as `[area, key, value]`. */
const storage = (page) =>
  page.evaluate(() =>
    ['localStorage', 'sessionStorage'].flatMap((area) =>
      Object.entries({ ...window[area] }).map(([key, value]) => [
        area,
        key,
        value,
      ]),
    ),
  );

/**
 * The entries that belong to a session or to an unfinished request, as
 * `[area, key]`: a failing assertion prints what it compares, and the values
 * don't belong in a CI log.
 */
const sessionEntries = async (page) =>
  (await storage(page))
    .filter(
      ([, key, value]) =>
        !key.startsWith('oidc.discoveryDocument.') &&
        !key.startsWith('oidc.keys.discoveryDocument') &&
        // An emptied key list.
        !(key.startsWith('oidc.keys.') && value === '[]'),
    )
    .map(([area, key]) => [area, key]);

test('sign-in returns to the app, signed in', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen).toMatchObject({ authorize: 1, token: 1 });
  expect(await sessionEntries(page)).not.toEqual([]);
});

test('a second load keeps the session', async ({ page, app, provider }) => {
  await signIn(page, app);
  await page.reload();
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen).toMatchObject({ authorize: 1, token: 1 });
});

test('sign-out returns with nobody signed in and nothing stored', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  await page.click('#logout');
  await expect.poll(() => provider.seen.endSession).toBe(1);
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(await sessionEntries(page)).toEqual([]);
  const stored = JSON.stringify(await storage(page));
  for (const secret of [...provider.seen.tokens, subject]) {
    expect(stored.includes(secret)).toBe(false);
  }
  await page.reload();
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
});

test('an error from the provider reaches the app', async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  await page.click('#deny');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  await expect(body(page)).toHaveAttribute('data-error', 'access_denied');
  expect(provider.seen.token).toBe(0);
  await page.reload();
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
});

test('a cancelled second sign-in keeps the earlier session', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  await page.click('#login');
  await page.click('#deny');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, subject);
  await expect(body(page)).toHaveAttribute('data-error', 'access_denied');
  expect(provider.seen.token).toBe(1);
  await page.reload();
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
});

test("an answer with a state the app didn't issue signs nobody in", async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  // The provider's answer to this sign-in, with a real code and another state.
  const approved = await page.request.get(
    new URL(await page.getAttribute('#approve', 'href'), page.url()).href,
    { maxRedirects: 0 },
  );
  const answer = new URL(approved.headers().location);
  answer.searchParams.set('state', 'not-issued-by-the-app');
  // Every key written from here on, kept across page loads: the app removes a
  // response once it has handled it, so what is left doesn't show it.
  await page.addInitScript(() => {
    const setItem = Storage.prototype.setItem;
    Storage.prototype.setItem = function (key, value) {
      const written = JSON.parse(sessionStorage.getItem('test.written') ?? '[]');
      setItem.call(
        sessionStorage,
        'test.written',
        JSON.stringify([...written, key]),
      );
      setItem.call(this, key, value);
    };
  });
  await page.goto(answer.href);
  await page.goto(startPage(app));
  await expectApp(page, '');
  const written = await page.evaluate(() =>
    JSON.parse(sessionStorage.getItem('test.written') ?? '[]'),
  );
  expect(
    written.filter((key) => key.startsWith('oidc.response.state.')),
  ).toEqual([]);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(0);
});

test('coming back without finishing leaves nobody signed in', async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  await page.goBack();
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(0);
  // The unfinished request doesn't stand in the way of the next one.
  await signIn(page, app);
});
