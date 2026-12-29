// One app in several tabs, which share the stored session. The provider accepts
// each refresh token once, and ends the session when one comes back.
import { body, expect, expectApp, signIn, startPage, subject, test } from './fixtures.mjs';

// The app refreshes after half of that, in all tabs at the same moment.
const everyThreeSeconds = { accessTokenSeconds: 6 };

test.use({ providerOptions: everyThreeSeconds });

/** Signs in and opens the app in `count` tabs. */
async function openTabs(context, app, count) {
  const first = await context.newPage();
  await signIn(first, app);
  const tabs = [first];
  while (tabs.length < count) {
    const tab = await context.newPage();
    await tab.goto(startPage(app));
    await expectApp(tab, subject);
    tabs.push(tab);
  }
  // Coming back from the sign-in page, the first one began with nobody.
  await first.evaluate(() => document.body.removeAttribute('data-had-nobody'));
  return tabs;
}

/** Waits until the provider has answered `count` more refreshes. */
async function moreRefreshes(provider, count, options) {
  const before = provider.seen.refreshes;
  await expect
    .poll(() => provider.seen.refreshes, options)
    .toBeGreaterThanOrEqual(before + count);
}

/** Every tab is signed in, always was, and has the token issued last. */
async function expectAllSignedIn(tabs, provider) {
  for (const tab of tabs) {
    await expect(async () => {
      const newest = provider.seen.tokens.at(-3);
      await expect(body(tab)).toHaveAttribute('data-access-token', newest, {
        timeout: 500,
      });
    }).toPass({ timeout: 10_000 });
    await expect(body(tab)).toHaveAttribute('data-user', subject);
    await expect(body(tab)).not.toHaveAttribute('data-had-nobody');
    await expect(body(tab)).not.toHaveAttribute('data-error');
  }
}

/**
 * Lets the next refresh wait, and tells which tab it came from. `seesItClose()`
 * waits until the provider notices that this tab has gone.
 */
async function holdNextRefresh(tabs, provider, hook) {
  let letGo;
  let closed;
  const held = new Promise((resolve) => (letGo = resolve));
  const arrived = new Promise((resolve) => {
    provider.hooks[hook] = (request) => {
      provider.hooks[hook] = null;
      closed = new Promise((gone) => request.socket.once('close', gone));
      resolve();
      return held;
    };
  });
  const sender = Promise.race(
    tabs.map(async (tab) => {
      await tab.waitForRequest((request) => request.url().endsWith('/token'));
      return tab;
    }),
  );
  await arrived;
  return { holder: await sender, letGo, seesItClose: () => closed };
}

test('tabs that refresh at the same moment stay signed in', async ({
  context,
  app,
  provider,
}) => {
  const tabs = await openTabs(context, app, 3);
  await moreRefreshes(provider, 4);
  await expectAllSignedIn(tabs, provider);
  expect(provider.seen.reused).toBe(0);
});

test('closing a tab while it refreshes lets another one refresh', async ({
  context,
  app,
  provider,
}) => {
  const tabs = await openTabs(context, app, 3);
  const { holder, letGo, seesItClose } = await holdNextRefresh(
    tabs,
    provider,
    'beforeRefresh',
  );
  await holder.close();
  await seesItClose();
  letGo();
  await moreRefreshes(provider, 2);
  await expectAllSignedIn(
    tabs.filter((tab) => tab !== holder),
    provider,
  );
  expect(provider.seen.reused).toBe(0);
});

test('a tab that hangs keeps nobody from refreshing', async ({
  context,
  app,
  provider,
}) => {
  test.setTimeout(120_000);
  const tabs = await openTabs(context, app, 3);
  // The first tab stops for 40 seconds, as soon as it is its turn.
  await tabs[0].evaluate(() => {
    const request = navigator.locks.request.bind(navigator.locks);
    let hung = false;
    navigator.locks.request = (name, options, callback) =>
      request(name, options, (lock) => {
        if (lock && !hung && !name.endsWith('.takeover')) {
          hung = true;
          localStorage.setItem('test.hung', 'true');
          const end = performance.now() + 40_000;
          while (performance.now() < end);
          localStorage.setItem('test.hung', 'over');
        }
        return callback(lock);
      });
  });
  const hung = () => tabs[1].evaluate(() => localStorage.getItem('test.hung'));
  await expect.poll(hung).toBe('true');
  await moreRefreshes(provider, 2, { timeout: 38_000 });
  expect(await hung()).toBe('true');
  await expect.poll(hung, { timeout: 45_000 }).toBe('over');
  await moreRefreshes(provider, 2);
  await expectAllSignedIn(tabs, provider);
  expect(provider.seen.reused).toBe(0);
});

test.describe('with a provider that revokes tokens', () => {
  test.use({ providerOptions: { ...everyThreeSeconds, revocation: true } });

  test('signing out in one tab wins over a refresh in another', async ({
    context,
    app,
    provider,
  }) => {
    const tabs = await openTabs(context, app, 2);
    const { holder, letGo } = await holdNextRefresh(
      tabs,
      provider,
      'beforeRefreshAnswer',
    );
    const other = tabs.find((tab) => tab !== holder);
    await other.click('#logout');
    await expect.poll(() => provider.seen.endSession).toBe(1);
    await expect(other).toHaveURL(startPage(app));
    await expectApp(other, '');
    letGo();
    await expectApp(holder, '');
    await expect
      .poll(() => provider.seen.revoked)
      .toContain(provider.seen.tokens.at(-2));
    await other.reload();
    await expectApp(other, '');
  });
});

test.describe('without Web Locks', () => {
  test.use({
    providerOptions: { ...everyThreeSeconds, toleratesReuse: true },
  });

  test('a tab whose refresh came second uses the session of the first', async ({
    context,
    app,
    provider,
  }) => {
    await context.addInitScript(() => {
      Object.defineProperty(Navigator.prototype, 'locks', { value: undefined });
    });
    const tabs = await openTabs(context, app, 2);
    await moreRefreshes(provider, 4);
    await expectAllSignedIn(tabs, provider);
    expect(provider.seen.reused).toBeGreaterThan(0);
  });
});
