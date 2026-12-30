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
    // an app may still hold from an earlier version.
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
