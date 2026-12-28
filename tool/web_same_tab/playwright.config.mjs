import { defineConfig } from '@playwright/test';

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
      ['oidc', 'oidc/example/web/redirect.html'],
      ['oidc_web_core', 'oidc_web_core/example/web/redirect.html'],
      ['redirect_5x', 'oidc_web_core/example/web/redirect_5x.html'],
    ].map(([name, page]) => ({
      name,
      testMatch: 'flows.spec.mjs',
      use: { redirectPage: `../../packages/${page}` },
    })),
    // The shipped page and script on their own.
    { name: 'page', testMatch: 'page.spec.mjs' },
  ],
});
