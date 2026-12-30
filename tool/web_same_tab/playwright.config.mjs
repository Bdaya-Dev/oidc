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
    // It stays open when the app has no such request. The four flows left out
    // expect a page that returns to the app then.
    {
      name: 'older_copy',
      testMatch: 'flows.spec.mjs',
      grepInvert: new RegExp(
        `(${[
          'finishing after a Cancel and a sign-out signs nobody in',
          'finishing a second time returns to the app',
          'finishing after a Cancel and another sign-in changes nothing',
          'finishing a sign-out after a newer sign-in signs nobody out',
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
