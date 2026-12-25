// PWA / offline: the service worker precaches the app shell, WASM runtime and core assets; with the network
// actually disabled (context.setOffline) the app still loads, routes, and transcribes with a language pack that
// was installed to IndexedDB while online. A pack that was never fetched fails cleanly offline and works after Retry.

import { AUDIO, expect, exportAs, FA_SCIENTISTS_ASR, openApp, openTranscriptFromJob, reference, segmentTexts, test, waitForJobSettled } from './helpers';

test.describe.configure({ mode: 'serial' });

/** Wait until the service worker controls this page and its versioned shell cache holds the full precache. */
async function waitForServiceWorker(page: import('@playwright/test').Page): Promise<{ version: string; entries: string[] }> {
  // The cache is filled entry-by-entry during install, so poll (from Node, awaiting each in-page state check)
  // until the worker controls the page and the shell cache holds the complete precache.
  const deadline = Date.now() + 60_000;
  for (;;) {
    const state = await page.evaluate(async () => {
      if (!('serviceWorker' in navigator) || !navigator.serviceWorker.controller) return { ready: false, n: 0 };
      const keys = await caches.keys();
      const shellKey = keys.find((k) => k.startsWith('goftar-shell-'));
      if (!shellKey) return { ready: false, n: 0 };
      const shell = await caches.open(shellKey);
      const urls = (await shell.keys()).map((r) => new URL(r.url).pathname);
      return {
        ready: urls.includes('/index.html') && urls.includes('/runtime/tinyasr.wasm') && urls.includes('/runtime/tinyasr-mt-relaxed.wasm') && urls.includes('/models/tinylid.bin.gz'),
        n: urls.length,
      };
    });
    if (state.ready) break;
    if (Date.now() > deadline) throw new Error(`service worker did not finish precaching (entries so far: ${state.n})`);
    await page.waitForTimeout(100);
  }
  return page.evaluate(async () => {
    const keys = await caches.keys();
    const shellKey = keys.find((k) => k.startsWith('goftar-shell-')) ?? '';
    const shell = shellKey ? await caches.open(shellKey) : null;
    const entries = shell ? (await shell.keys()).map((r) => new URL(r.url).pathname).sort() : [];
    return { version: shellKey.replace('goftar-shell-', ''), entries };
  });
}

test('offline after one online visit: app shell, routes and Persian transcription work with the network disabled', async ({ page, context, errors }) => {
  // Requests that fail while the browser is offline log console errors; that is the expected state here.
  errors.ignore(/ERR_INTERNET_DISCONNECTED|Failed to load resource|net::ERR_/);

  await openApp(page);
  const { version, entries } = await waitForServiceWorker(page);
  expect(version).toMatch(/^[0-9a-f]{12}$/);

  // Precache: shell, hashed assets, WASM runtime, VAD / paragraph / TinyLID core models, icons, fonts — but not
  // the optional FFmpeg core or the large language packs.
  for (const needle of ['/index.html', '/models/silero_vad.onnx.gz', '/models/tinypar.tpar.gz', '/models/tinylid.bin.gz', '/runtime/tinyasr.wasm', '/runtime/tinyasr-relaxed.wasm', '/manifest.webmanifest']) {
    expect(entries, `precache should contain ${needle}`).toContain(needle);
  }
  expect(entries.some((e) => e.startsWith('/assets/index-') && e.endsWith('.js'))).toBe(true);
  expect(entries.some((e) => e.startsWith('/assets/index-') && e.endsWith('.css'))).toBe(true);
  expect(entries.some((e) => e.startsWith('/ffmpeg/'))).toBe(false);
  expect(entries.some((e) => /^\/models\/.*\.tzf\.gz$/.test(e))).toBe(false);

  // While online, install the Persian pack (stored in IndexedDB `goftar-models`).
  await openApp(page, '/models');
  await page.locator('.model-row[data-model-id="fa"]').getByRole('button', { name: 'Download', exact: true }).click();
  await expect(page.locator('.model-row[data-model-id="fa"]')).toHaveAttribute('data-installed', 'true', { timeout: 120_000 });

  // ---- Network off ---------------------------------------------------------------------------------------------
  await context.setOffline(true);
  expect(await page.evaluate(() => navigator.onLine)).toBe(false);

  // Proof the network is really disabled for this page: an uncached same-origin file cannot be fetched, and a
  // cross-origin host is unreachable.
  const blocked = await page.evaluate(async () => {
    const sameOrigin = await fetch(`/models/fr-de.tzf.gz?probe=${Date.now()}`).then(() => 'unexpected-success', () => 'blocked');
    const crossOrigin = await fetch('https://example.com/', { mode: 'no-cors' }).then(() => 'unexpected-success', () => 'blocked');
    return { sameOrigin, crossOrigin };
  });
  expect(blocked).toEqual({ sameOrigin: 'blocked', crossOrigin: 'blocked' });

  // A full reload works from the SW cache and stays cross-origin isolated (COOP/COEP added by the service worker).
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('main h1').first()).toBeVisible();
  expect(await page.evaluate(() => ({ coi: crossOriginIsolated, sab: typeof SharedArrayBuffer !== 'undefined' }))).toEqual({ coi: true, sab: true });
  // The status badge (shown in the mobile top bar) reflects the offline state after the reload.
  await expect(page.locator('.mobile-topbar .badge')).toHaveText('Offline');
  await expect(page.locator('aside.sidebar .sidebar-meta a', { hasText: 'Privacy' })).toHaveAttribute('href', '#/privacy');
  await expect(page.locator('.privacy-pill')).toHaveCount(0);

  // Deep-link navigation that the server would normally answer with index.html is served by the SW fallback.
  await page.goto('/some/deep/link/that/does/not/exist/on/the/server', { waitUntil: 'load' });
  await expect(page.locator('main h1').first()).toBeVisible();
  expect(await page.evaluate(() => crossOriginIsolated)).toBe(true);
  await expect(page.getByRole('heading', { name: 'Speech to text, entirely in your browser.' })).toBeVisible();

  // Describe the offline state on the home page and go to Audio & Video through the sidebar.
  await page.locator('aside.sidebar nav a.nav-item', { hasText: 'Audio & Video' }).click();
  await expect(page.locator('.dropzone')).toBeVisible();

  // Real transcription with no network: WASM + TinyLID/VAD/paragraph model come from the precache, the Persian
  // pack from IndexedDB.
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('.dropzone input[type=file]').first().setInputFiles(AUDIO.faScientists);
  const job = page.locator('.job-row').first();
  expect(await waitForJobSettled(job)).toBe('done');
  await expect(job).toContainText('RTF');

  const projectId = await openTranscriptFromJob(page, job);
  expect(projectId).toMatch(/^prj/);
  expect(await segmentTexts(page)).toEqual([FA_SCIENTISTS_ASR]);

  // Exports are generated locally, so they work offline too.
  const srt = await exportAs(page, 'SRT', 'Export subtitles');
  expect(srt.text).toContain(FA_SCIENTISTS_ASR.split(' ')[0]);
  expect(srt.text).toMatch(/--> \d{2}:\d{2}:\d{2},\d{3}/);

  // The project is persisted locally and listed offline.
  await page.getByRole('link', { name: 'Back to Projects' }).click();
  await expect(page.locator('.project-card')).toHaveCount(1);

  // Back online the app reports it.
  await context.setOffline(false);
  await expect
    .poll(async () => page.evaluate(() => navigator.onLine), { timeout: 10_000 })
    .toBe(true);
});

test('offline, a pack that was never fetched fails cleanly; after reconnecting, Retry installs it and finishes the job', async ({ page, context, errors }) => {
  errors.ignore(/ERR_INTERNET_DISCONNECTED|Failed to load resource|net::ERR_/);

  await openApp(page);
  await waitForServiceWorker(page);
  // Nothing installed: the English multi-language pack (en-ru-uk) has never been fetched.

  await context.setOffline(true);
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('main h1').first()).toBeVisible();
  await page.locator('aside.sidebar nav a.nav-item', { hasText: 'Audio & Video' }).click();
  await expect(page.locator('.dropzone')).toBeVisible();

  const ref = reference('en-islands.wav');
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await page.locator('select[aria-label="Manual"]').selectOption('en');
  await page.locator('.dropzone input[type=file]').first().setInputFiles(AUDIO.enIslands);
  const job = page.locator('.job-row').first();
  expect(await waitForJobSettled(job)).toBe('error');
  // The failure is reported in the row with the reason; no partial project is created without any words.
  await expect(job.getByRole('alert')).toContainText('Could not install');
  await expect(job.getByRole('button', { name: 'Retry' })).toBeVisible();
  await expect(job.getByRole('button', { name: 'Open transcript' })).toHaveCount(0);
  await expect(job.getByRole('button', { name: 'Open partial transcript' })).toHaveCount(0);

  // Network back: Retry re-runs the job, installs the bundled pack and finishes normally.
  await context.setOffline(false);
  await expect.poll(async () => page.evaluate(() => navigator.onLine), { timeout: 10_000 }).toBe(true);
  await job.getByRole('button', { name: 'Retry' }).click();
  expect(await waitForJobSettled(page.locator('.job-row').first())).toBe('done');
  const done = page.locator('.job-row').first();
  await expect(done).toContainText('English');
  await openTranscriptFromJob(page, done);
  const text = (await segmentTexts(page)).join(' ');
  expect(text.toLowerCase()).toContain('indian ocean');
  expect(text.toLowerCase()).toContain(ref.normalized.split(' ').slice(-2).join(' '));
});
