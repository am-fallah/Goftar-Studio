// Model manager: catalog of 38 packs, bundled-preview install + verify + remove, offline/local mode with
// checksum-verified local file import (wrong pack and corrupt file rejected), and a self-hosted custom mirror.

import fs from 'node:fs';
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { BUNDLED_MODEL, expect, openApp, pick, setSwitch, test } from './helpers';

test.describe.configure({ mode: 'serial' });

function row(page: import('@playwright/test').Page, id: string) {
  return page.locator(`.model-row[data-model-id="${id}"]`);
}

test('catalog lists 38 packs with 2 bundled previews; bundled Persian pack installs, verifies and is removed', async ({ page }) => {
  await openApp(page, '/models');
  await expect(page.locator('.model-row')).toHaveCount(38);

  // Bundled previews are marked before anything is installed.
  for (const id of ['fa', 'en-ru-uk']) {
    await expect(row(page, id)).toHaveAttribute('data-installed', 'false');
    await expect(row(page, id)).toContainText('Bundled preview');
  }
  const bundledCount = await page.locator('.model-row', { hasText: 'Bundled preview' }).count();
  expect(bundledCount).toBe(2);

  // Filters: all / installed / bundled.
  const filter = page.locator('[role="group"][aria-label="Filter"]');
  await expect(filter.getByRole('button', { name: 'All · 38', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await filter.getByRole('button', { name: 'Bundled · 2', exact: true }).click();
  await expect(page.locator('.model-row')).toHaveCount(2);
  await filter.getByRole('button', { name: 'Installed · 0', exact: true }).click();
  await expect(page.locator('.model-row')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'No results' })).toBeVisible();
  await filter.getByRole('button', { name: 'All · 38', exact: true }).click();
  await expect(page.locator('.model-row')).toHaveCount(38);

  // Search by language name narrows the list and keeps the Persian pack.
  const search = page.getByRole('searchbox', { name: 'Search models or languages…' });
  await search.fill('Persian');
  await expect(row(page, 'fa')).toBeVisible();
  const narrowed = await page.locator('.model-row').count();
  expect(narrowed).toBeLessThan(38);
  expect(narrowed).toBeGreaterThan(0);
  await search.fill('');
  await expect(page.locator('.model-row')).toHaveCount(38);

  // Download the bundled Persian preview (served from this app — no external network needed).
  await row(page, 'fa').getByRole('button', { name: 'Download', exact: true }).click();
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true', { timeout: 120_000 });
  await expect(row(page, 'fa')).toContainText('Installed');
  await expect(row(page, 'fa')).toContainText('from bundled preview copy');
  await expect(row(page, 'fa')).not.toContainText('Bundled preview');
  await expect(row(page, 'fa').getByRole('button', { name: 'Verify' })).toBeVisible();
  await filter.getByRole('button', { name: 'Installed · 1', exact: true }).click();
  await expect(page.locator('.model-row')).toHaveCount(1);
  await filter.getByRole('button', { name: 'All · 38', exact: true }).click();

  // Verify re-hashes the stored bytes against the pinned SHA-256.
  await row(page, 'fa').getByRole('button', { name: 'Verify' }).click();
  await expect(page.getByText('Checksum verified.', { exact: true })).toBeVisible();
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true');

  // Installed state lives in IndexedDB: it survives a reload (and the engine will now use the stored copy).
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('.model-row')).toHaveCount(38);
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true');
  await expect(row(page, 'fa')).toContainText('from bundled preview copy');
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'false');

  // Remove: confirm dialog, then the pack is gone and the bundled preview badge returns.
  await row(page, 'fa').getByRole('button', { name: 'Remove', exact: true }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('heading', { name: 'Remove model?' })).toBeVisible();
  await dialog.getByRole('button', { name: 'Remove', exact: true }).click();
  await expect(dialog).toHaveCount(0);
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'false');
  await expect(row(page, 'fa')).toContainText('Bundled preview');
  await expect(page.getByText('Model removed.', { exact: true })).toBeVisible();
});

test('offline/local mode refuses remote packs; local import verifies the checksum and rejects wrong or corrupt files', async ({ page }) => {
  const external: string[] = [];
  page.on('request', (r) => {
    if (/huggingface\.co|raw\.githubusercontent\.com|github\.com/.test(r.url())) external.push(r.url());
  });
  await openApp(page, '/models');
  await pick(page, 'Model source', 'Offline / local');

  // A pack that is neither bundled nor on disk cannot be installed in Offline / local mode: the app never
  // contacts Hugging Face or GitHub, so the attempt fails cleanly with a readable error.
  await row(page, 'fr-de').getByRole('button', { name: 'Download', exact: true }).click();
  await expect(row(page, 'fr-de').getByRole('alert')).toContainText('Could not install French, German from any source.');
  await expect(row(page, 'fr-de')).toHaveAttribute('data-installed', 'false');
  expect(external).toEqual([]);

  // Import the real bundled Persian pack from disk: it is unpacked, hashed and compared with the pinned checksum.
  const fileInput = page.locator('input[type=file][accept*=".tzf"]');
  await row(page, 'fa').getByRole('button', { name: 'Import file' }).click();
  await fileInput.setInputFiles(BUNDLED_MODEL);
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true', { timeout: 60_000 });
  await expect(row(page, 'fa')).toContainText('from local file');
  await expect(page.getByText('Model verified and installed from the local file.', { exact: true })).toBeVisible();

  // The wrong pack under another model's row is rejected (size/checksum do not match).
  await row(page, 'en-ru-uk').getByRole('button', { name: 'Import file' }).click();
  await fileInput.setInputFiles(BUNDLED_MODEL);
  await expect(row(page, 'en-ru-uk').getByRole('alert')).toContainText(/Unexpected model size|Integrity check failed/);
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'false');

  // A file that starts like gzip but is corrupt is rejected as "not valid gzip data"; plain non-gzip bytes fall
  // back to the "already raw" path and are rejected by the size/checksum check.
  await row(page, 'en-ru-uk').getByRole('button', { name: 'Import file' }).click();
  await fileInput.setInputFiles({ name: 'broken.tzf.gz', mimeType: 'application/gzip', buffer: Buffer.from([0x1f, 0x8b, 0x08, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05]) });
  await expect(row(page, 'en-ru-uk').getByRole('alert')).toContainText('not valid gzip data');
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'false');

  await row(page, 'en-ru-uk').getByRole('button', { name: 'Import file' }).click();
  await fileInput.setInputFiles({ name: 'notes.tzf', mimeType: 'application/octet-stream', buffer: Buffer.from('this is not a model file') });
  await expect(row(page, 'en-ru-uk').getByRole('alert')).toContainText(/Unexpected model size|Integrity check failed/);
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'false');
  expect(external).toEqual([]);

  // Bundled preview packs are the one exception: they can still be installed offline from the app itself.
  await row(page, 'en-ru-uk').getByRole('button', { name: 'Download', exact: true }).click();
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'true', { timeout: 120_000 });
  await expect(row(page, 'en-ru-uk')).toContainText('from bundled preview copy');

  // Reload: source mode and both installed packs persist; the remote-only pack is still not installed.
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('[role="group"][aria-label="Model source"]').getByRole('button', { name: 'Offline / local', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true');
  await expect(row(page, 'en-ru-uk')).toHaveAttribute('data-installed', 'true');
  await expect(row(page, 'fr-de')).toHaveAttribute('data-installed', 'false');

  // Verify passes on the imported pack (stored bytes match the pinned SHA-256).
  await row(page, 'fa').getByRole('button', { name: 'Verify' }).click();
  await expect(page.getByText('Checksum verified.', { exact: true })).toBeVisible();
});

test('Remote-only mode downloads from a configured self-hosted mirror and never contacts Hugging Face or GitHub', async ({ page }) => {
  const gz = fs.readFileSync(BUNDLED_MODEL);
  const hits: string[] = [];
  const server = http.createServer((req, res) => {
    const url = (req.url ?? '').split('?')[0];
    hits.push(`${req.method} ${url}`);
    const cors = { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Methods': 'GET, OPTIONS', 'Access-Control-Allow-Headers': '*' };
    if (req.method === 'OPTIONS') {
      res.writeHead(204, cors);
      res.end();
      return;
    }
    if (req.method === 'GET' && url === '/mirror/fa.tzf.gz') {
      res.writeHead(200, { ...cors, 'Content-Type': 'application/gzip', 'Content-Length': String(gz.byteLength), 'Cache-Control': 'no-store' });
      res.end(gz);
      return;
    }
    res.writeHead(404, { ...cors, 'Content-Type': 'text/plain' });
    res.end('not found');
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as AddressInfo).port;

  const external: string[] = [];
  page.on('request', (r) => {
    if (/huggingface\.co|raw\.githubusercontent\.com|github\.com/.test(r.url())) external.push(r.url());
  });

  try {
    await openApp(page, '/models');
    await pick(page, 'Model source', 'Remote only');
    const mirror = page.locator('#custom-mirror');
    await mirror.fill(`http://127.0.0.1:${port}/mirror/`);
    await setSwitch(page, 'Use GitHub raw as an extra mirror', false);

    // Settings persist across reloads.
    await page.reload({ waitUntil: 'load' });
    await expect(page.locator('[role="group"][aria-label="Model source"]').getByRole('button', { name: 'Remote only', exact: true })).toHaveAttribute('aria-pressed', 'true');
    await expect(page.locator('#custom-mirror')).toHaveValue(`http://127.0.0.1:${port}/mirror/`);
    await expect(page.getByRole('switch', { name: 'Use GitHub raw as an extra mirror', exact: true })).toHaveAttribute('aria-checked', 'false');

    // Install the Persian pack: in Remote-only mode the bundled copy is skipped, so the custom mirror is hit first.
    await row(page, 'fa').getByRole('button', { name: 'Download', exact: true }).click();
    await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true', { timeout: 120_000 });
    await expect(row(page, 'fa')).toContainText('from custom mirror');
    expect(hits.some((h) => h === 'GET /mirror/fa.tzf.gz')).toBe(true);
    expect(external).toEqual([]);

    // The mirrored bytes were checksum-verified; the stored pack verifies again.
    await row(page, 'fa').getByRole('button', { name: 'Verify' }).click();
    await expect(page.getByText('Checksum verified.', { exact: true })).toBeVisible();
    await expect(row(page, 'fa')).toHaveAttribute('data-installed', 'true');
    expect(external).toEqual([]);
  } finally {
    await new Promise<void>((resolve) => server.close(() => resolve()));
  }
});
