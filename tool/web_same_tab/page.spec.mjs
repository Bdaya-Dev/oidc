// The shipped redirect page and its script on their own: the page an app copies,
// served under the policies and mistakes a real host can have. The test plays
// the app, on the channels the page talks to.
import { readFile } from 'node:fs/promises';

import { test as base, expect } from '@playwright/test';

import { listen } from './servers.mjs';

const shipped = new URL(
  '../../packages/oidc_web_core/example/web/redirect.html',
  import.meta.url,
);
const script = new URL(
  '../../packages/oidc_web_core/lib/redirect.js',
  import.meta.url,
);
const scriptPath = '/packages/oidc_web_core/redirect.js';
const strictPolicy =
  "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'";

const test = base.extend({
  // What the server does; a test changes it before it opens the page.
  site: async ({}, use) => {
    const site = {
      policy: null,
      // 'ok', 'missing' or 'rewritten' (index.html for every unknown address).
      script: 'ok',
      edit: (html) => html,
    };
    const server = await listen(async (req, res, url) => {
      const send = (status, type, content, headers = {}) =>
        res.writeHead(status, { 'content-type': type, ...headers }).end(content);
      if (url.pathname === '/redirect.html') {
        const html = site.edit(await readFile(shipped, 'utf8'));
        return send(
          200,
          'text/html; charset=utf-8',
          html,
          site.policy ? { 'content-security-policy': site.policy } : {},
        );
      }
      if (url.pathname === scriptPath && site.script === 'ok') {
        return send(200, 'text/javascript', await readFile(script));
      }
      if (url.pathname === '/' || site.script === 'rewritten') {
        return send(200, 'text/html', '<!DOCTYPE html><title>App</title>');
      }
      return send(404, 'text/plain', 'not found');
    });
    site.origin = server.origin;
    await use(site);
    await server.close();
  },
  // The app's tab: listens on both channels and can answer the page.
  app: async ({ page, site }, use) => {
    await page.goto(site.origin);
    await page.evaluate(() => {
      window.received = { request: [], redirect: [] };
      window.channels = {};
      for (const name of ['request', 'redirect']) {
        const channel = new BroadcastChannel(`oidc_flutter_web/${name}`);
        channel.onmessage = (event) => {
          window.received[name].push(event.data);
          if (name === 'redirect' && window.answers) {
            for (const answer of window.answers) channel.postMessage(answer);
          }
        };
        window.channels[name] = channel;
      }
    });
    await use({
      answerWith: (...answers) =>
        page.evaluate((list) => {
          window.answers = list;
        }, answers),
      received: (name) =>
        page.evaluate((key) => window.received[key], name),
      /** Opens the redirect page in a tab of its own, as a sign-in does. */
      open: async (suffix, prepare) => {
        const context = page.context();
        if (prepare) await context.addInitScript(prepare);
        const [popup] = await Promise.all([
          context.waitForEvent('page'),
          page.evaluate(
            (address) => void window.open(address),
            `${site.origin}/redirect.html${suffix}`,
          ),
        ]);
        return popup;
      },
    });
  },
});

// A tab that stays open, to read what it shows.
const stayOpen = () => {
  window.close = () => {
    window.closeAsked = true;
  };
};

const ack = (fields) => JSON.stringify({ v: 2, type: 'ack', ...fields });
const title = (tab) => tab.locator('#oidc-title');
const detail = (tab) => tab.locator('#oidc-detail');
const card = (tab) => tab.locator('#oidc-card');
const closeAsked = (tab) => tab.evaluate(() => window.closeAsked === true);

test('relays the whole address and closes once the app says ok', async ({
  site,
  app,
}) => {
  await app.answerWith(ack({ status: 'ok' }));
  const tab = await app.open('?code=c&state=s#extra=1');
  await tab.waitForEvent('close');
  const [message] = await app.received('redirect');
  expect(JSON.parse(message)).toEqual({
    v: 2,
    type: 'redirect',
    uri: `${site.origin}/redirect.html?code=c&state=s#extra=1`,
  });
});

test("shows the app's error and stays open", async ({ app }) => {
  await app.answerWith(ack({ status: 'error', message: '<b>no</b>' }));
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect(title(tab)).toHaveText('Something went wrong');
  await expect(detail(tab)).toHaveText('<b>no</b>');
  await expect(card(tab)).toHaveAttribute('data-state', 'error');
  expect(await closeAsked(tab)).toBe(false);
});

test('ignores what it does not know, in a message and beside it', async ({
  app,
}) => {
  await app.answerWith(
    'not json',
    JSON.stringify({ v: 3, type: 'ack', status: 'error' }),
    JSON.stringify({ v: 2, type: 'later-type' }),
    ack({ status: 'ok', laterField: true }),
  );
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect(detail(tab)).toHaveText('');
  await expect(title(tab)).toHaveText(
    'All done. You can now close this tab and return to the app.',
  );
  expect(await closeAsked(tab)).toBe(true);
});

test("shows the provider's error at once", async ({ app }) => {
  const tab = await app.open(
    '?error=access_denied&error_description=Refused' +
      '&error_uri=https%3A%2F%2Fop.example%2Fwhy',
    stayOpen,
  );
  await expect(detail(tab)).toHaveText('Refused');
  await expect(tab.locator('#oidc-error-uri a')).toHaveAttribute(
    'href',
    'https://op.example/why',
  );
  await expect(tab.locator('#oidc-error-uri a')).toHaveAttribute(
    'rel',
    'noopener noreferrer',
  );
  // The app hears of the refusal too.
  await expect.poll(async () => (await app.received('redirect')).length).toBe(1);
  expect(await closeAsked(tab)).toBe(true);
});

test('shows an error address of another scheme as text', async ({ app }) => {
  const tab = await app.open(
    '#error=access_denied&error_uri=javascript%3Aalert(1)',
    stayOpen,
  );
  await expect(detail(tab)).toHaveText('access_denied');
  await expect(tab.locator('#oidc-error-uri')).toHaveText('javascript:alert(1)');
  await expect(tab.locator('#oidc-error-uri a')).toHaveCount(0);
});

test('passes a front-channel logout on and keeps a marker', async ({
  site,
  app,
}) => {
  const tab = await app.open('?requestType=front-channel-logout', stayOpen);
  await expect(title(tab)).toHaveText(/^You have been signed out/);
  expect(await closeAsked(tab)).toBe(true);
  const address = `${site.origin}/redirect.html?requestType=front-channel-logout`;
  await expect.poll(() => app.received('request')).toEqual([address]);
  expect(await app.received('redirect')).toEqual([]);
  expect(
    await tab.evaluate(() =>
      localStorage.getItem('oidc.request.front-channel-logout'),
    ),
  ).toBe(address);
  expect(
    await tab.evaluate(() => localStorage.getItem('oidc.keys.request')),
  ).toBe('["front-channel-logout"]');
});

test('says the tab can be closed when the app does not answer', async ({
  page,
  app,
}) => {
  await page.context().clock.install();
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect.poll(async () => (await app.received('redirect')).length).toBe(1);
  await tab.clock.runFor(10_000);
  await expect(title(tab)).toHaveText(
    'You can now close this tab and return to the app.',
  );
  expect(await closeAsked(tab)).toBe(true);
});

test('says so when the browser has no cross-tab messaging', async ({ app }) => {
  const tab = await app.open('?code=c&state=s', () => {
    window.close = () => {
      window.closeAsked = true;
    };
    // The app's tab is loaded already, so it keeps its own.
    delete window.BroadcastChannel;
  });
  await expect(detail(tab)).toHaveText(/does not support cross-tab messaging/);
  expect(await closeAsked(tab)).toBe(true);
});

test('stays on the page for a sign-in in another tab', async ({
  page,
  app,
}) => {
  await page.evaluate(() =>
    localStorage.setItem(
      'oidc.state.s',
      JSON.stringify({
        options: { webLaunchMode: 'newPage' },
        original_uri: '/elsewhere',
      }),
    ),
  );
  await app.answerWith(ack({ status: 'ok' }));
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect(title(tab)).toHaveText(/^All done/);
  expect(new URL(tab.url()).pathname).toBe('/redirect.html');
  expect(await app.received('redirect')).toHaveLength(1);
  expect(
    await page.evaluate(() => localStorage.getItem('oidc.response.state.s')),
  ).toBe(tab.url());
});

test('a tab the app opened stays when there is no such request', async ({
  page,
  app,
}) => {
  // The app stores its requests here, and has none open.
  await page.evaluate(() => localStorage.setItem('oidc.keys.state', '[]'));
  await app.answerWith(ack({ status: 'ok' }));
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect(title(tab)).toHaveText(/^All done/);
  expect(new URL(tab.url()).pathname).toBe('/redirect.html');
});

test('reads the page even from a script tag above it', async ({
  page,
  site,
  app,
}) => {
  site.edit = (html) => {
    const tag = /<script[^>]*><\/script>/.exec(html)[0];
    return html
      .replace(tag, '')
      .replace('</head>', `${tag.replace(' defer', '')}</head>`)
      .replace('id="oidc-card"', 'id="oidc-card" data-redirect-channel="mine"');
  };
  await page.evaluate(() => {
    window.mine = 0;
    new BroadcastChannel('mine').onmessage = () => window.mine++;
  });
  await app.open('?code=c&state=s', stayOpen);
  await expect.poll(() => page.evaluate(() => window.mine)).toBe(1);
});

test('works under a strict content security policy', async ({ site, app }) => {
  site.policy = strictPolicy;
  await app.answerWith(ack({ status: 'ok' }));
  const tab = await app.open('?code=c&state=s', () => {
    window.close = () => {};
    window.violations = [];
    document.addEventListener('securitypolicyviolation', (event) =>
      window.violations.push(event.violatedDirective),
    );
  });
  await expect(title(tab)).toHaveText(/^All done/);
  expect(await tab.evaluate(() => window.violations)).toEqual([]);
});

for (const [name, mode] of [
  ['tells the person to go back when the script is missing', 'missing'],
  ['tells the person to go back when the script is rewritten', 'rewritten'],
]) {
  test(name, async ({ site, app }) => {
    site.script = mode;
    site.policy = strictPolicy;
    const tab = await app.open('?code=c&state=s', stayOpen);
    await tab.waitForLoadState('load');
    await expect(detail(tab)).toHaveText(
      'If this page does not change, close it and return to the app.',
    );
    await expect(detail(tab)).toBeVisible();
    expect(await app.received('redirect')).toEqual([]);
  });
}

test("takes its texts from the page's attributes", async ({ site, app }) => {
  site.edit = (html) =>
    html
      .replace('Completing your request...</h3>', 'Un instant</h3>')
      .replace(/data-success="[^"]*"/, 'data-success="<i>Terminé</i>"');
  const tab = await app.open('?code=c&state=s', stayOpen);
  // Posted only once the script listens.
  await expect.poll(async () => (await app.received('redirect')).length).toBe(1);
  await expect(title(tab)).toHaveText('Un instant');
  await expect(detail(tab)).toHaveText('');
  await tab.evaluate(
    (answer) => new BroadcastChannel('oidc_flutter_web/redirect').postMessage(answer),
    ack({ status: 'ok' }),
  );
  // The message a tab posts reaches the other channels of that tab too.
  await expect(title(tab)).toHaveText('<i>Terminé</i>');
});

test('works without the elements and attributes of the page', async ({
  page,
  site,
  app,
}) => {
  site.edit = (html) =>
    html.replace(/<main[\s\S]*<\/main>/, '<p>Back to the app.</p>');
  await app.answerWith(ack({ status: 'ok' }));
  const errors = [];
  page.context().on('weberror', (error) => errors.push(error.error().message));
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect.poll(() => closeAsked(tab)).toBe(true);
  expect(errors).toEqual([]);
});

test('speaks on the channels the page names', async ({ page, site, app }) => {
  site.edit = (html) =>
    html.replace(
      'id="oidc-card"',
      'id="oidc-card" data-redirect-channel="mine/redirect" ' +
        'data-request-channel="mine/request"',
    );
  await page.evaluate(() => {
    window.mine = [];
    for (const name of ['mine/redirect', 'mine/request']) {
      new BroadcastChannel(name).onmessage = () => window.mine.push(name);
    }
  });
  const heard = () => page.evaluate(() => window.mine);
  await app.open('?code=c&state=s', stayOpen);
  // Before the next tab: Chrome can lose a message which is still on its way
  // when the app's tab opens another one.
  await expect.poll(heard).toEqual(['mine/redirect']);
  await app.open('?requestType=front-channel-logout', stayOpen);
  await expect.poll(heard).toEqual(['mine/redirect', 'mine/request']);
});

test('uses its own texts when the attributes are gone', async ({
  site,
  app,
}) => {
  site.edit = (html) => html.replace(/\sdata-[a-z-]+="[^"]*"/g, '');
  await app.answerWith(ack({ status: 'error' }));
  const tab = await app.open('?code=c&state=s', stayOpen);
  await expect(title(tab)).toHaveText('Something went wrong');
  await expect(detail(tab)).toHaveText(/could not be completed/);
});
