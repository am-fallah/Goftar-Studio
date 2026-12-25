// Playwright end-to-end configuration.
//
// The E2E suite runs against the PRODUCTION build (`npm run preview`, which sets COOP/COEP headers and registers
// the service worker) and exercises the real TinyASR WASM engine — nothing is mocked. Media fixtures are generated
// once by `node scripts/make-fixtures.mjs` (see tests/fixtures/README). Chromium's fake capture device feeds the
// converted Persian FLEURS clip to the Live page as a looping microphone.
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig, devices } from '@playwright/test';

const root = path.dirname(fileURLToPath(import.meta.url));
const baseURL = process.env.E2E_BASE_URL ?? 'http://127.0.0.1:4173';
const fakeMic = process.env.E2E_MIC_WAV ?? path.join(root, 'tests/fixtures/generated/fa-scientists.pcm16.wav');

export default defineConfig({
  testDir: 'tests/e2e',
  outputDir: 'test-results',
  // Real inference, an ffmpeg.wasm cold start and a 3.5-minute clip run in the suite; individual waits are generous.
  timeout: 240_000,
  expect: { timeout: 20_000 },
  fullyParallel: false,
  workers: 1,
  retries: 0,
  forbidOnly: Boolean(process.env.CI),
  reporter: [['list'], ['html', { open: 'never', outputFolder: 'playwright-report' }]],
  use: {
    baseURL,
    viewport: { width: 1360, height: 900 },
    locale: 'en-US',
    acceptDownloads: true,
    trace: 'retain-on-failure',
    screenshot: 'only-on-failure',
    video: 'off',
  },
  projects: [
    {
      name: 'chromium',
      use: {
        ...devices['Desktop Chrome'],
        viewport: { width: 1360, height: 900 },
        launchOptions: {
          args: [
            '--use-fake-ui-for-media-stream',
            '--use-fake-device-for-media-stream',
            `--use-file-for-fake-audio-capture=${fakeMic}`,
            '--autoplay-policy=no-user-gesture-required',
          ],
        },
      },
    },
  ],
  webServer: {
    command: 'npm run preview',
    url: baseURL,
    reuseExistingServer: true,
    timeout: 120_000,
    stdout: 'ignore',
    stderr: 'pipe',
  },
});
