import { defineConfig } from '@playwright/test';

const redirectPageOf = (name) =>
  `../../packages/${name}/example/web/redirect.html`;

export default defineConfig({
  testDir: '.',
  forbidOnly: true,
  retries: 0,
  workers: 1,
  timeout: 60_000,
  expect: { timeout: 20_000 },
  reporter: [
    ['list'],
    ['json', { outputFile: 'report/results.json' }],
  ],
  // The installed Chrome, so no browser is downloaded.
  use: { channel: 'chrome' },
  projects: [
    // The flows, with each copy of the redirect page that apps are told to
    // take: the two that load the package's script, and the self-contained one
    // for oidc 5.x.
    ...[
      ['oidc', redirectPageOf('oidc')],
      ['oidc_web_core', redirectPageOf('oidc_web_core')],
      [
        'redirect_5x',
        '../../packages/oidc_web_core/example/web/redirect_5x.html',
      ],
    ].map(([name, redirectPage]) => ({
      name,
      testMatch: 'flows.spec.mjs',
      use: { redirectPage },
    })),
    // Apps may keep the page they copied from an earlier version. This is the
    // one of oidc 5.0.2, unchanged: a page for this test, not one to copy.
    {
      name: 'older_copy',
      testMatch: 'flows.spec.mjs',
      grep: new RegExp(
        `(${[
          'sign-in returns to the app, signed in',
          'sign-out returns with nobody signed in and nothing stored',
          'an error from the provider reaches the app',
          'a sign-in works after the tab of the one before was closed',
        ].join('|')})$`,
      ),
      use: { redirectPage: 'pages/redirect_5.0.2.html' },
    },
    // What several tabs do doesn't depend on the page.
    {
      name: 'tabs',
      testMatch: 'tabs.spec.mjs',
      use: { redirectPage: redirectPageOf('oidc_web_core') },
    },
    {
      name: 'session',
      testMatch: 'session.spec.mjs',
      use: { redirectPage: redirectPageOf('oidc_web_core') },
    },
    // The shipped page and script on their own.
    { name: 'page', testMatch: 'page.spec.mjs' },
  ],
});
