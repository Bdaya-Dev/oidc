// What happens to a signed-in session when the provider can't be reached, and
// when the app asks for two refreshes at once.
import {
  body,
  expect,
  expectApp,
  signIn,
  subject,
  test,
} from './fixtures.mjs';

test("a session that start-up can't check is kept, and restored later", async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  // Without the stored keys, the next start has to load them.
  await page.evaluate((jwks) => {
    for (const key of Object.keys(localStorage)) {
      if (key.includes(jwks)) localStorage.removeItem(key);
    }
  }, `${provider.origin}/jwks`);
  provider.down.add('/jwks');
  await page.reload();
  await expect(body(page)).toHaveAttribute('data-kept', 'keysUnavailable');
  await expectApp(page, '');

  provider.down.delete('/jwks');
  await page.click('#restore');
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  // The kept session signed the person in, not a new visit to the provider.
  expect(provider.seen.authorize).toBe(1);
});

test('two refresh calls at the same time send the refresh token once', async ({
  page,
  app,
  provider,
}) => {
  // Web Locks would make the second call wait its turn and find the first one's
  // session, so it would send nothing even without sharing the refresh.
  await page.addInitScript(() => {
    Object.defineProperty(Navigator.prototype, 'locks', { value: undefined });
  });
  await signIn(page, app);
  await page.click('#refresh-twice');
  await expect(body(page)).toHaveAttribute('data-refreshed', /.+/);
  const newest = provider.seen.tokens.at(-3);
  await expect(body(page)).toHaveAttribute(
    'data-refreshed',
    `${newest} ${newest}`,
  );
  await expect(body(page)).not.toHaveAttribute('data-error');
  // The code exchange and one refresh.
  expect(provider.seen.token).toBe(2);
  expect(provider.seen.reused).toBe(0);
});
