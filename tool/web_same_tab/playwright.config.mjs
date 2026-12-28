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
  // One project per copy of the redirect page that apps are told to take.
  projects: ['oidc', 'oidc_web_core'].map((name) => ({
    name,
    use: {
      redirectPage: `../../packages/${name}/example/web/redirect.html`,
    },
  })),
});
