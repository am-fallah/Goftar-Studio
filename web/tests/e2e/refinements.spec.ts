// Final Refinement pass: developer attribution, removed promotional privacy badges, the refined Graphite live
// recording stage, and the official model update flow.
//
// The model update test intercepts Hugging Face API/download requests with deterministic SIMULATED upstream
// fixtures (no external network); real upstream connectivity is tested separately in
// tests/unit/upstream-live.test.ts (opt-in, GOFTAR_LIVE_UPSTREAM=1).

import { createHash } from 'node:crypto';
import { gzipSync } from 'node:zlib';
import { expect, openApp, test } from './helpers';

test.describe.configure({ mode: 'serial' });

const DEVELOPER = 'AmirMohammad Fallah';
const EMAIL = 'a.m.fallah@aol.com';
const HF = 'https://huggingface.co';
const REPO_PATH = '/api/models/TelegramMessenger/TinyASR';

function sha256(buf: Buffer): string {
  return createHash('sha256').update(buf).digest('hex');
}

function makeTzf(version: number, seed: number, size = 96): Buffer {
  const out = Buffer.alloc(size);
  out.write(`TZF${version}`, 0, 'latin1');
  for (let i = 4; i < size; i++) out[i] = (seed + i * 13) & 0xff;
  return out;
}

test('developer credit is discreet in Settings → About; promotional privacy badges are gone', async ({ page }) => {
  await openApp(page, '/');
  // No privacy pill, no promotional claims in the shell or Home page.
  await expect(page.locator('.privacy-pill')).toHaveCount(0);
  const home = page.locator('main');
  await expect(home).not.toContainText('100% on-device');
  await expect(home).not.toContainText('Nothing leaves this browser');
  await expect(home).not.toContainText('never leaves');
  // Quiet sidebar footer: version + Privacy / Licenses links.
  const meta = page.locator('aside.sidebar .sidebar-meta');
  await expect(meta).toBeVisible();
  await expect(meta.getByRole('link', { name: 'Privacy' })).toHaveAttribute('href', '#/privacy');
  await expect(meta.getByRole('link', { name: 'Licenses' })).toHaveAttribute('href', '#/licenses');
  await expect(meta).toContainText(/v?2\.0\.0/);
  // The developer credit is not repeated in the sidebar or page headers.
  await expect(page.locator('aside.sidebar')).not.toContainText(DEVELOPER);
  await expect(page.locator('aside.sidebar')).not.toContainText(EMAIL);

  // Settings → About carries the credit with a clickable mailto link.
  await openApp(page, '/settings?s=about');
  await expect(page.locator('main h1')).toHaveText('Settings');
  const about = page.locator('section[aria-labelledby="set-about"]');
  await expect(about).toBeVisible();
  await expect(about).toContainText('Developer');
  await expect(about).toContainText(DEVELOPER);
  const mail = about.locator(`a[href="mailto:${EMAIL}"]`);
  await expect(mail).toBeVisible();
  await expect(mail).toHaveText(EMAIL);
  // Upstream attribution stays intact next to it.
  await expect(about).toContainText('TinyASR');
  await expect(about).toContainText('dkaraush/tinyasr');
  await expect(about).toContainText('TelegramMessenger/TinyASR');
  await expect(about).toContainText('GPL-3.0-or-later');

  // Privacy page still states what stays local, now including user-initiated update checks.
  await openApp(page, '/privacy');
  await expect(page.locator('main h1')).toHaveText('What happens to your data');
  const privacy = page.locator('main');
  await expect(privacy).toContainText('After the app is loaded, it only uses the network when you ask it to:');
  await expect(privacy).toContainText('Checking for language pack updates from the Models page.');
  await expect(privacy).toContainText('the check never runs on its own');
  await expect(privacy).toContainText('Audio, transcripts and project data are never included');
});

test('live recording stage: integrated waveform, Graphite blue rounded start button, readable placeholder and clear states', async ({ page }) => {
  await openApp(page, '/live');
  await expect(page.locator('main h1')).toHaveText('Live microphone');
  const stage = page.locator('.live-stage');
  await expect(stage).toBeVisible();
  await expect(stage).toHaveAttribute('data-state', 'idle');
  await expect(stage.locator('.badge').first()).toHaveText('Ready');

  // Waveform is a direct child of the stage (no nested waveform container).
  const waveform = stage.locator(':scope > .waveform');
  await expect(waveform).toBeVisible();
  await expect(page.locator('.waveform-well')).toHaveCount(0);
  expect(await waveform.locator('span').count()).toBeGreaterThan(12);
  expect(await page.locator('.live-stage .waveform').evaluate((el) => el.parentElement?.className)).toContain('live-stage');

  // Atmospheric accent treatment is localized to the stage; the input meter keeps its gradient.
  const stageBg = await stage.evaluate((el) => getComputedStyle(el).backgroundImage);
  expect(stageBg).toContain('radial-gradient');
  const stageRadius = await stage.evaluate((el) => getComputedStyle(el).borderRadius);
  expect(stageRadius).toBe('20px');
  const meterBg = await page.locator('.level-meter > div').evaluate((el) => getComputedStyle(el).backgroundImage);
  expect(meterBg).toContain('linear-gradient');
  await expect(page.locator('.live-level-head')).toContainText('Input level');
  await expect(page.locator('.level-meter')).toHaveAttribute('role', 'meter');

  // Balanced head: status badges first, timer on the right at 0:00 when ready.
  await expect(stage.locator('.live-status-group .badge').first()).toBeVisible();
  await expect(stage.locator('.timer')).toHaveText('0:00');
  const timerSize = await stage.locator('.timer').evaluate((el) => parseFloat(getComputedStyle(el).fontSize));
  expect(timerSize).toBeGreaterThanOrEqual(28);

  // Start button: Graphite blue rounded rectangle (not a red pill), labelled "Start recording".
  const start = stage.getByRole('button', { name: 'Start recording', exact: true });
  await expect(start).toBeVisible();
  const startStyle = await start.evaluate((el) => {
    const cs = getComputedStyle(el);
    return { radius: cs.borderRadius, bg: cs.backgroundColor, h: parseFloat(cs.height) };
  });
  expect(startStyle.radius).toBe('11px');
  const rgb = /rgba?\((\d+),\s*(\d+),\s*(\d+)/.exec(startStyle.bg);
  expect(rgb).not.toBeNull();
  const [r, g, b] = [Number(rgb![1]), Number(rgb![2]), Number(rgb![3])];
  // Blue-dominant accent (accent #2F6FE0 light or #5E9BFF dark), definitely not red.
  expect(b).toBeGreaterThan(r + 40);
  expect(b).toBeGreaterThan(g);
  expect(startStyle.h).toBeGreaterThanOrEqual(42);
  // Red is reserved for active recording: no rec dot is shown before recording starts, and the idle waveform is muted.
  await expect(stage.locator('.rec-dot')).toHaveCount(0);
  const idleBarOpacity = await waveform.locator('span').first().evaluate((el) => Number(getComputedStyle(el).opacity));
  expect(idleBarOpacity).toBeLessThan(0.4);

  // Vocabulary placeholder is the shortened copy, readable with ellipsis styling and a full-text title.
  const hints = page.locator('#live-hints');
  await expect(hints).toHaveAttribute('placeholder', 'Names, titles or topics (optional)');
  await expect(hints).toHaveAttribute('title', 'Names, titles or topics (optional)');
  // The shipped stylesheet keeps long placeholders on one line with an ellipsis (Chromium does not expose
  // text-overflow/white-space through getComputedStyle(input, '::placeholder'), so check the CSS rules itself).
  const phRules = await page.evaluate(() => {
    const out: Array<{ selector: string; textOverflow: string; whiteSpace: string; overflow: string }> = [];
    const walk = (rules: CSSRuleList) => {
      for (const rule of Array.from(rules)) {
        if ('cssRules' in rule) walk((rule as CSSGroupingRule).cssRules);
        if (rule instanceof CSSStyleRule && rule.selectorText.includes('.input::placeholder')) {
          const st = rule.style;
          out.push({ selector: rule.selectorText, textOverflow: st.textOverflow, whiteSpace: st.whiteSpace, overflow: st.overflow });
        }
      }
    };
    for (const sheet of Array.from(document.styleSheets)) {
      try {
        walk(sheet.cssRules);
      } catch {
        /* ignore inaccessible sheets */
      }
    }
    return out;
  });
  expect(phRules.some((r) => r.textOverflow === 'ellipsis' && r.whiteSpace === 'nowrap' && r.overflow === 'hidden')).toBe(true);
  // The input itself is a real text field with the full placeholder text available.
  await expect(hints).toBeVisible();
  await expect(hints).toBeEditable();
  // The input is not clipped horizontally at desktop width.
  const hintBox = await hints.evaluate((el) => ({ scroll: el.scrollWidth, client: el.clientWidth }));
  expect(hintBox.scroll).toBeLessThanOrEqual(hintBox.client + 1);

  // Dark theme keeps the same blue start button and stage gradient.
  await page.evaluate(() => {
    const raw = localStorage.getItem('goftar.settings.v1');
    const s = raw ? JSON.parse(raw) : {};
    localStorage.setItem('goftar.settings.v1', JSON.stringify({ ...s, theme: 'dark' }));
  });
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark');
  const darkStart = await stage.getByRole('button', { name: 'Start recording', exact: true }).evaluate((el) => getComputedStyle(el).backgroundColor);
  expect(darkStart).toBe('rgb(94, 155, 255)'); // #5E9BFF
  expect(await stage.evaluate((el) => getComputedStyle(el).backgroundImage)).toContain('radial-gradient');

  // Persian RTL renders the same stage with the translated placeholder and no overflow.
  await page.evaluate(() => {
    const raw = localStorage.getItem('goftar.settings.v1');
    const s = raw ? JSON.parse(raw) : {};
    localStorage.setItem('goftar.settings.v1', JSON.stringify({ ...s, uiLang: 'fa' }));
  });
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  await expect(page.locator('.live-stage')).toHaveAttribute('data-state', 'idle');
  await expect(page.locator('.live-stage > .waveform')).toBeVisible();
  const faHints = page.locator('#live-hints');
  await expect(faHints).toHaveAttribute('placeholder', 'نام‌ها، عنوان‌ها یا موضوع‌ها (اختیاری)');
  await expect(page.locator('.live-stage').getByRole('button', { name: 'شروع ضبط', exact: true })).toBeVisible();
  const overflow = await page.evaluate(() => ({ scroll: document.documentElement.scrollWidth, inner: window.innerWidth }));
  expect(overflow.scroll).toBeLessThanOrEqual(overflow.inner);
});

test('official model updates: user-initiated check, incompatible revision, compatible update, rollback, error and offline states', async ({ page }) => {
  await openApp(page, '/models');
  await expect(page.locator('main h1')).toHaveText('Language packs');
  const panel = page.locator('.model-updates');
  await expect(panel).toBeVisible();
  await expect(panel.getByRole('heading', { name: 'Model updates' })).toBeVisible();
  // Nothing has checked yet; no background request is made while the page loads.
  await expect(panel).toContainText('Never checked');
  await expect(panel.getByRole('button', { name: 'Check for updates' })).toBeEnabled();
  await expect(panel.getByRole('button', { name: /Update all/ })).toHaveCount(0);

  // Install the bundled Persian preview pack (local, verified against the pinned catalog SHA-256).
  const row = page.locator('.model-row[data-model-id="fa"]');
  await row.getByRole('button', { name: 'Download', exact: true }).click();
  await expect(row).toHaveAttribute('data-installed', 'true', { timeout: 120_000 });

  // ---- Simulated upstream (route-intercepted Hugging Face responses) ------------------------------------------
  const incompatibleRaw = makeTzf(8, 21); // TZF8: newer than the bundled runtime reads
  const incompatibleGz = Buffer.from(gzipSync(incompatibleRaw));
  const compatibleRaw = makeTzf(7, 77, 160);
  const compatibleGz = Buffer.from(gzipSync(compatibleRaw));
  const REV_A = 'a1'.repeat(20);
  const REV_B = 'b2'.repeat(20);
  const state = {
    rev: REV_A,
    gz: incompatibleGz,
    oid: sha256(incompatibleGz),
    fail: false,
    requests: [] as string[],
  };
  await page.route(`${HF}/**`, async (route) => {
    const url = new URL(route.request().url());
    state.requests.push(url.pathname + url.search);
    const headers = { 'access-control-allow-origin': '*', 'content-type': 'application/json' };
    if (state.fail) return route.fulfill({ status: 503, headers, body: '{"error":"unavailable"}' });
    if (url.pathname === REPO_PATH) {
      return route.fulfill({ status: 200, headers, body: JSON.stringify({ id: 'TelegramMessenger/TinyASR', sha: state.rev, lastModified: '2026-12-24T10:00:00.000Z' }) });
    }
    if (url.pathname === `${REPO_PATH}/tree/${state.rev}/models`) {
      return route.fulfill({
        status: 200,
        headers,
        body: JSON.stringify([{ type: 'file', path: 'models/fa.tzf.gz', size: state.gz.byteLength, lfs: { oid: state.oid, size: state.gz.byteLength } }]),
      });
    }
    if (url.pathname === `${REPO_PATH}/commits/main`) {
      return route.fulfill({ status: 200, headers, body: JSON.stringify([{ title: 'Refresh Persian language pack', date: '2026-12-24T09:00:00.000Z' }]) });
    }
    if (url.pathname === `/TelegramMessenger/TinyASR/resolve/${state.rev}/models/fa.tzf.gz`) {
      return route.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*', 'content-type': 'application/gzip' }, body: state.gz });
    }
    return route.fulfill({ status: 404, headers, body: '{}' });
  });

  // ---- Check for updates ----------------------------------------------------------------------------------------
  await panel.getByRole('button', { name: 'Check for updates' }).click();
  await expect(panel).toContainText(/Last checked: /);
  await expect(panel).toContainText(`Upstream revision ${REV_A.slice(0, 10)}`);
  await expect(panel).toContainText('Latest commit: Refresh Persian language pack');
  await expect(panel).toContainText('1 compatible update(s) available.');
  expect(state.requests).toContain(REPO_PATH);
  expect(state.requests).toContain(`${REPO_PATH}/tree/${REV_A}/models`);
  expect(state.requests).toContain(`${REPO_PATH}/commits/main?limit=1`);
  await expect(row).toHaveAttribute('data-update-state', 'update-available');
  await expect(row).toContainText('Update available');
  await expect(row).toContainText(`Latest revision ${REV_A.slice(0, 8)}`);
  await expect(row).toContainText('Installed revision 7a22af6e');
  await expect(row.getByRole('button', { name: 'Update', exact: true })).toBeEnabled();
  await expect(panel.getByRole('button', { name: 'Update all (1)' })).toBeEnabled();

  // The last successful check time is persisted across reloads (cached in localStorage, shown offline too).
  const cacheRaw = await page.evaluate(() => localStorage.getItem('goftar.modelUpdates.v1'));
  expect(cacheRaw).toContain(REV_A);

  // ---- Incompatible revision: reported as requiring an app update, never installed -----------------------------
  await row.getByRole('button', { name: 'Update', exact: true }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'needs a newer app version' })).toBeVisible();
  await expect(row).toHaveAttribute('data-update-state', 'requires-app-update');
  await expect(row).toContainText('Requires app update');
  await expect(row).toContainText('requires a newer TinyASR runtime');
  await expect(row).toContainText('TZF8');
  await expect(panel).toContainText('1 update(s) need a newer TinyASR runtime than this app includes and were not installed.');
  await expect(panel.getByRole('button', { name: /Update all/ })).toHaveCount(0);
  await expect(row.getByRole('button', { name: 'Update', exact: true })).toHaveCount(0);
  await expect(row.getByRole('button', { name: 'Restore previous' })).toHaveCount(0);
  // The installed pack is intact.
  await row.getByRole('button', { name: 'Verify' }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'Checksum verified.' })).toBeVisible();
  await expect(row).toContainText('from bundled preview copy');

  // ---- Compatible revision: Update all downloads, verifies, swaps and keeps the previous copy -------------------
  state.rev = REV_B;
  state.gz = compatibleGz;
  state.oid = sha256(compatibleGz);
  await panel.getByRole('button', { name: 'Check for updates' }).click();
  await expect(panel).toContainText(`Upstream revision ${REV_B.slice(0, 10)}`);
  await expect(row).toHaveAttribute('data-update-state', 'update-available');
  await expect(panel.getByRole('button', { name: 'Update all (1)' })).toBeEnabled();
  await panel.getByRole('button', { name: 'Update all (1)' }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'was updated to the latest revision' })).toBeVisible();
  await expect(row).toHaveAttribute('data-update-state', 'up-to-date');
  await expect(row).toContainText('Up to date');
  await expect(row).toContainText(`Installed revision ${REV_B.slice(0, 8)}`);
  await expect(row).toContainText('from Hugging Face (TelegramMessenger/TinyASR)');
  await expect(row).toHaveAttribute('data-has-backup', 'true');
  await expect(row.getByRole('button', { name: 'Restore previous' })).toBeEnabled();
  await expect(panel).toContainText('All installed models match the latest upstream revision.');
  const downloadUrl = `TelegramMessenger/TinyASR/resolve/${REV_B}/models/fa.tzf.gz`;
  expect(state.requests.some((r) => r === `/${downloadUrl}`)).toBe(true);
  // Updated content verifies against the hash recorded at update time.
  await row.getByRole('button', { name: 'Verify' }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'Checksum verified.' }).last()).toBeVisible();

  // Persisted state after reload: check metadata and the updated revision survive; no automatic re-check.
  const before = state.requests.length;
  await page.reload({ waitUntil: 'load' });
  await expect(row).toHaveAttribute('data-installed', 'true');
  await expect(row).toHaveAttribute('data-update-state', 'up-to-date');
  await expect(panel).toContainText(`Upstream revision ${REV_B.slice(0, 10)}`);
  await expect(panel).toContainText(/Last checked: /);
  expect(state.requests.length).toBe(before);
  await expect(row.getByRole('button', { name: 'Restore previous' })).toBeVisible();

  // ---- Rollback to the previous working version -----------------------------------------------------------------
  await row.getByRole('button', { name: 'Restore previous' }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'Previous version restored.' })).toBeVisible();
  await expect(row).toHaveAttribute('data-update-state', 'update-available');
  await expect(row).toHaveAttribute('data-has-backup', 'false');
  await expect(row).toContainText('Installed revision 7a22af6e');
  await expect(row).toContainText('from bundled preview copy');
  await expect(row.getByRole('button', { name: 'Restore previous' })).toHaveCount(0);
  await row.getByRole('button', { name: 'Verify' }).click();
  await expect(page.locator('.toast-msg').filter({ hasText: 'Checksum verified.' }).last()).toBeVisible();

  // ---- Upstream error state keeps the cached update information ----------------------------------------------
  state.fail = true;
  await panel.getByRole('button', { name: 'Check for updates' }).click();
  const alert = panel.getByRole('alert');
  await expect(alert).toContainText('Update check failed: Hugging Face returned HTTP 503.');
  await expect(panel).toContainText(`Upstream revision ${REV_B.slice(0, 10)}`);
  await expect(row).toHaveAttribute('data-update-state', 'update-available');

  // ---- Offline state -------------------------------------------------------------------------------------------
  await page.context().setOffline(true);
  await expect(panel.getByRole('status').filter({ hasText: 'Offline. Updates can be checked when a connection is available.' })).toBeVisible();
  await expect(panel.getByRole('button', { name: 'Check for updates' })).toBeDisabled();
  await expect(row.getByRole('button', { name: 'Update', exact: true })).toBeDisabled();
  await page.context().setOffline(false);
  await expect(panel.getByRole('status').filter({ hasText: 'Offline. Updates can be checked' })).toHaveCount(0);
  await expect(panel.getByRole('button', { name: 'Check for updates' })).toBeEnabled();
});
