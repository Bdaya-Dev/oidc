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
  // One project per copy of the redirect page that apps are told to take.
  // What several tabs do doesn't depend on it.
  projects: [
    ...['oidc', 'oidc_web_core'].map((name) => ({
      name,
      testMatch: 'flows.spec.mjs',
      use: { redirectPage: redirectPageOf(name) },
    })),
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
  ],
});
