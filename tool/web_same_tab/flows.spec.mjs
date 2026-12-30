// Sign-in and sign-out in one browser tab: the page is left for the provider
// and the app starts again on the way back, which no in-app test survives. A
// sign-in in a new tab must leave nothing for such a start.
import {
  body,
  expect,
  expectApp,
  newTabStartPage,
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

/**
 * Opens a page of the provider that signs the person out of the app: it loads
 * the app's logout address in a frame (OpenID Connect Front-Channel Logout).
 */
async function logOutAtProvider(page, app, provider, issuer) {
  await page.goto(`${provider.origin}/authorize`);
  const address =
    `${app.origin}/redirect.html?` +
    new URLSearchParams({ requestType: 'front-channel-logout', iss: issuer });
  await page.evaluate(
    (src) =>
      new Promise((resolve) => {
        const frame = document.createElement('iframe');
        frame.onload = resolve;
        frame.src = src;
        document.body.append(frame);
      }),
    address,
  );
}

test('a logout by the provider while the app is closed ends the session', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  await logOutAtProvider(page, app, provider, provider.origin);
  await page.goto(startPage(app));
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(await sessionEntries(page)).toEqual([]);
  await signIn(page, app);
  await page.reload();
  await expectApp(page, subject);
});

test('a logout by the provider while the app runs ends the session', async ({
  page,
  app,
  provider,
  context,
}) => {
  await signIn(page, app);
  const other = await context.newPage();
  await logOutAtProvider(other, app, provider, provider.origin);
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  await page.reload();
  await expectApp(page, '');
  expect(await sessionEntries(page)).toEqual([]);
});

test('a logout by another provider changes nothing', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);
  await logOutAtProvider(page, app, provider, 'https://other.example.com');
  await page.goto(startPage(app));
  await expectApp(page, subject);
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

test.describe('with a revocation endpoint', () => {
  test.use({ providerOptions: { revocation: true } });

  test('signing in to another account replaces the user', async ({
    page,
    app,
    provider,
  }) => {
    await signIn(page, app);
    const [accessToken, refreshToken, idToken] = provider.seen.tokens;
    await page.click('#login');
    provider.person.subject = 'another-person';
    await page.click('#approve');
    await expect(page).toHaveURL(startPage(app));
    await expectApp(page, 'another-person');
    await expect(body(page)).not.toHaveAttribute('data-error');
    await expect
      .poll(() => provider.seen.revoked)
      .toEqual([refreshToken, accessToken]);

    await page.reload();
    await expectApp(page, 'another-person');
    const stored = JSON.stringify(await storage(page));
    for (const secret of [accessToken, refreshToken, idToken, subject]) {
      expect(stored.includes(secret)).toBe(false);
    }
    expect(provider.seen).toMatchObject({ authorize: 2, token: 2 });
  });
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

/** Goes back until the sign-in page is there. */
async function backToSignIn(page) {
  await page.goBack({ waitUntil: 'commit' });
  await expect(page.locator('#approve')).toBeVisible();
}

test('going back after a Cancel and finishing signs in', async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  await page.click('#deny');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  await expect(body(page)).toHaveAttribute('data-error', 'access_denied');

  await backToSignIn(page);
  await page.click('#approve');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(1);
});

test('finishing after a Cancel and a sign-out signs nobody in', async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  await page.click('#deny');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  await page.click('#forget');
  await expect(body(page)).toHaveAttribute('data-forgotten', 'true');

  await backToSignIn(page);
  await page.click('#approve');
  await expect(page).toHaveURL(`${app.origin}/`);
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(0);
});

test('finishing a second time returns to the app', async ({
  page,
  app,
  provider,
}) => {
  await signIn(page, app);

  await backToSignIn(page);
  await page.click('#approve');
  await expect(page).toHaveURL(`${app.origin}/`);
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(1);
});

/** Clicks on "sign in", and returns the new tab or popup that this opens. */
async function clickSignIn(page, button = '#login') {
  const opened = page.waitForEvent('popup');
  await page.click(button);
  return opened;
}

/** Starts a sign-in in a popup, and returns that popup with its sign-in page. */
async function openPopup(page) {
  const popup = await clickSignIn(page, '#login-popup');
  await expect(popup.locator('#approve')).toBeVisible();
  return popup;
}

/** The requests that the app keeps for sign-ins and sign-outs under way. */
const requests = async (page) =>
  (await sessionEntries(page))
    .map(([, key]) => key)
    .filter((key) => key.startsWith('oidc.state.'));

const accessToken = (page) => body(page).getAttribute('data-access-token');

/** Checks that finishing an ended request in [page] has changed nothing. */
async function expectUnchanged(page, app, token) {
  await expect(page).toHaveURL(`${app.origin}/`);
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(await accessToken(page)).toBe(token);
}

test('finishing after a Cancel and another sign-in changes nothing', async ({
  page,
  app,
  provider,
}) => {
  await openSignIn(page, app);
  await page.click('#deny');
  await expect(page).toHaveURL(startPage(app));
  await expectApp(page, '');
  const popup = await openPopup(page);
  await popup.click('#approve');
  await expectApp(page, subject);
  const token = await accessToken(page);
  await expect.poll(() => requests(page)).toEqual([]);

  await backToSignIn(page);
  await page.click('#approve');
  await expectUnchanged(page, app, token);
  expect(provider.seen.token).toBe(1);
});

test('a sign-in that works ends one that is open in a popup', async ({
  page,
  app,
  provider,
}) => {
  await page.goto(startPage(app));
  await expectApp(page, '');
  const older = await openPopup(page);
  const newer = await openPopup(page);
  await newer.click('#approve');
  await expectApp(page, subject);
  const token = await accessToken(page);
  await expect.poll(() => requests(page)).toEqual([]);

  const closed = older.waitForEvent('close');
  await older.click('#approve');
  await closed;
  await page.reload();
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(await accessToken(page)).toBe(token);
  expect(provider.seen).toMatchObject({ authorize: 2, token: 1 });
});

test('an older sign-in that finishes late leaves a newer popup open', async ({
  page,
  app,
  provider,
  context,
}) => {
  await openSignIn(page, app);
  const other = await context.newPage();
  await other.goto(startPage(app));
  await expectApp(other, '');
  const popup = await openPopup(other);
  await page.click('#approve');
  await expectApp(page, subject);

  await popup.click('#approve');
  await expectApp(other, subject);
  await expect(body(other)).not.toHaveAttribute('data-error');
  expect(await accessToken(other)).not.toBe(await accessToken(page));
  expect(provider.seen).toMatchObject({ authorize: 2, token: 2 });
});

test('a sign-in without a page leaves a popup open', async ({
  page,
  app,
  provider,
}) => {
  await page.goto(startPage(app));
  await expectApp(page, '');
  const popup = await openPopup(page);
  await page.click('#login-silent');
  await expectApp(page, subject);
  const token = await accessToken(page);

  await popup.click('#approve');
  await expect(body(page)).not.toHaveAttribute('data-access-token', token);
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen).toMatchObject({ authorize: 2, token: 2 });
});

test.describe('with a provider that asks before it signs out', () => {
  test.use({ providerOptions: { confirmsSignOut: true } });

  test('finishing a sign-out after a newer sign-in signs nobody out', async ({
    page,
    app,
  }) => {
    await signIn(page, app);
    await page.click('#logout');
    await expect(page.locator('#leave')).toBeVisible();
    await page.goBack();
    await expectApp(page, subject);
    const older = await accessToken(page);
    const popup = await openPopup(page);
    await popup.click('#approve');
    await expect(body(page)).not.toHaveAttribute('data-access-token', older);
    const token = await accessToken(page);
    await expect.poll(() => requests(page)).toEqual([]);

    await page.goForward({ waitUntil: 'commit' });
    await page.click('#leave');
    await expectUnchanged(page, app, token);
  });
});

/** Starts a sign-in in a new tab, and returns that tab. */
async function openSignInTab(page, address) {
  // The app's own view of the tab it opens, for [showsTabAsClosed].
  await page.addInitScript(() => {
    const { open } = window;
    window.open = (...parameters) => (window.openedTab = open(...parameters));
  });
  await page.goto(address);
  await expectApp(page, '');
  return clickSignIn(page);
}

/** Waits until the browser tells the app that the tab it has opened is closed. */
const showsTabAsClosed = (page) =>
  expect.poll(() => page.evaluate(() => window.openedTab.closed)).toBe(true);

/**
 * Waits until the app has looked at the tab of its sign-in again. It does so
 * every 250 ms, and this counts along in the same page.
 */
const appHasLooked = (page) =>
  page.evaluate(
    () =>
      new Promise((resolve) => {
        let left = 3;
        const timer = setInterval(() => {
          left -= 1;
          if (left > 0) return;
          clearInterval(timer);
          resolve();
        }, 250);
      }),
  );

/**
 * Starts a sign-in in a new tab, whose redirect page runs [script] first,
 * cancels it there, and waits until the tab has closed itself.
 */
async function cancelInNewTab(page, app, script) {
  const tab = await openSignInTab(page, newTabStartPage(app));
  await tab.addInitScript(
    `if (location.pathname === '/redirect.html') (${script})();`,
  );
  await tab.click('#deny');
  await expect(body(page)).toHaveAttribute('data-error', 'access_denied');
  await expect.poll(() => tab.isClosed()).toBe(true);
}

test('a Cancel in a new tab is reported once when its message is lost', async ({
  page,
  app,
  provider,
}) => {
  await cancelInNewTab(page, app, () => {
    BroadcastChannel.prototype.postMessage = () => {};
  });
  await page.reload();
  await expectApp(page, '');
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen.token).toBe(0);
});

test('a sign-in works after the tab of the one before was closed', async ({
  page,
  app,
  provider,
}) => {
  const first = await openSignInTab(page, newTabStartPage(app));
  await expect(first.locator('#approve')).toBeVisible();
  await appHasLooked(page);
  await first.close();
  await showsTabAsClosed(page);
  await appHasLooked(page);
  await expect(body(page)).not.toHaveAttribute('data-error');

  const second = await clickSignIn(page);
  await second.click('#approve');
  await expectApp(page, subject);
  await expect(body(page)).not.toHaveAttribute('data-error');
  expect(provider.seen).toMatchObject({ authorize: 2, token: 1 });
});

test.describe('with a provider that separates its tab later', () => {
  test.use({
    providerOptions: { openerPolicy: 'same-origin', greetsFirst: true },
  });

  test('a new tab that only a later page separates signs in', async ({
    page,
    app,
  }) => {
    const tab = await openSignInTab(page, newTabStartPage(app));
    await expect(tab.locator('#continue')).toBeVisible();
    // The app sees the tab with a page in it at first, and then as closed.
    await appHasLooked(page);
    await tab.click('#continue');
    await expect(tab.locator('#approve')).toBeVisible();
    await showsTabAsClosed(page);
    await appHasLooked(page);
    await expect(body(page)).not.toHaveAttribute('data-error');

    await tab.click('#approve');
    await expectApp(page, subject);
    await expect(body(page)).not.toHaveAttribute('data-error');
    await expect.poll(() => tab.isClosed()).toBe(true);
  });
});

test.describe('with the headers of a multi-threaded Flutter app', () => {
  test.use({
    appHeaders: {
      'cross-origin-opener-policy': 'same-origin',
      'cross-origin-embedder-policy': 'credentialless',
    },
  });

  test('an app that separates itself from its tabs signs in', async ({
    page,
    app,
  }) => {
    const tab = await openSignInTab(page, newTabStartPage(app));
    await expect(tab.locator('#approve')).toBeVisible();
    await showsTabAsClosed(page);
    await appHasLooked(page);
    await expect(body(page)).not.toHaveAttribute('data-error');

    await tab.click('#approve');
    await expectApp(page, subject);
    await expect(body(page)).not.toHaveAttribute('data-error');
    await expect.poll(() => tab.isClosed()).toBe(true);
  });
});

test.describe('with a provider that separates its tab from the app', () => {
  test.use({ providerOptions: { openerPolicy: 'same-origin' } });

  test('a Cancel in a new tab is reported once when that tab is slow', async ({
    page,
    app,
    provider,
  }) => {
    // The app has long handled the answer when the page goes on.
    await cancelInNewTab(page, app, () => {
      const { postMessage } = BroadcastChannel.prototype;
      BroadcastChannel.prototype.postMessage = function (message) {
        postMessage.call(this, message);
        const end = Date.now() + 2000;
        while (Date.now() < end);
      };
    });
    await page.reload();
    await expectApp(page, '');
    await expect(body(page)).not.toHaveAttribute('data-error');
    expect(provider.seen.token).toBe(0);
  });

  test('a new tab whose sign-in page takes its time signs in', async ({
    page,
    app,
    provider,
  }) => {
    // The app sees the tab open and empty at first, and then as closed.
    provider.hooks.beforeSignInPage = () => appHasLooked(page);
    const tab = await openSignInTab(page, newTabStartPage(app));
    await expect(tab.locator('#approve')).toBeVisible();
    await showsTabAsClosed(page);
    await appHasLooked(page);
    await tab.click('#approve');
    await expectApp(page, subject);
    await expect(body(page)).not.toHaveAttribute('data-error');
  });

  test('finishing after a minute back in the app signs in at the next start', async ({
    page,
    app,
    provider,
  }) => {
    // Playwright tells every page that it is visible and has the focus.
    await page.clock.install();
    const tab = await openSignInTab(page, newTabStartPage(app));
    await expect(tab.locator('#approve')).toBeVisible();
    await showsTabAsClosed(page);
    await page.clock.runFor(45_000);
    await expect(body(page)).not.toHaveAttribute('data-error');
    await page.clock.runFor(16_000);
    await expect(body(page)).toHaveAttribute('data-error', /window was closed/);

    await tab.click('#approve');
    await expect
      .poll(async () => (await sessionEntries(page)).map(([, key]) => key))
      .toContainEqual(expect.stringContaining('oidc.response.state.'));
    await page.reload();
    await expectApp(page, subject);
    await expect(body(page)).not.toHaveAttribute('data-error');
    expect(provider.seen.token).toBe(1);
  });

  test('a new tab closes itself when the app stores its requests elsewhere', async ({
    page,
    app,
  }) => {
    // An app that takes longer to answer than the tab needs to go elsewhere.
    await page.addInitScript(() => {
      const { postMessage, close } = BroadcastChannel.prototype;
      BroadcastChannel.prototype.postMessage = function (message) {
        setTimeout(() => postMessage.call(this, message), 1000);
      };
      BroadcastChannel.prototype.close = function () {
        setTimeout(() => close.call(this), 2000);
      };
    });
    const address = `${newTabStartPage(app)}&store=memory`;
    const tab = await openSignInTab(page, address);
    await tab.click('#approve');
    await expectApp(page, subject);
    await expect.poll(() => tab.isClosed()).toBe(true);
  });
});
