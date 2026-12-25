#!/usr/bin/env node
// Capture the curated documentation screenshots in docs/screenshots/ from a running preview build, using the real
// engine (the bundled Persian / English packs and the generated test fixtures) — no mocked data.
//
// Prerequisite: `npm run build` + `npm run preview` (default http://127.0.0.1:4174) and generated fixtures
// (`node scripts/make-fixtures.mjs`).
//
// Usage: node scripts/screenshots.mjs [--base http://127.0.0.1:4174] [--out docs/screenshots]
// Optional: CHROME_PATH=<chromium executable> to use a specific browser build.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const argOf = (name, fallback) => {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 && process.argv[i + 1] ? process.argv[i + 1] : fallback;
};
const BASE = argOf('base', 'http://127.0.0.1:4174');
const OUT = path.resolve(ROOT, argOf('out', 'docs/screenshots'));
const FIX = path.join(ROOT, 'tests/fixtures');
const FA = path.join(FIX, 'audio/fa-scientists.wav');
const FA2 = path.join(FIX, 'audio/fa-competition.wav');
const EN = path.join(FIX, 'audio/en-islands.wav');
const VIDEO = path.join(FIX, 'generated/video-fa.mp4');

const { chromium } = await import('playwright');
fs.mkdirSync(OUT, { recursive: true });
const browser = await chromium.launch({ headless: true, executablePath: process.env.CHROME_PATH });
const problems = [];

async function settle(page, ms = 450) {
  await page.evaluate(() => document.fonts.ready.then(() => undefined)).catch(() => undefined);
  await page.waitForTimeout(ms);
}

async function shot(page, name, opts = {}) {
  await settle(page, opts.wait ?? 450);
  const file = path.join(OUT, name);
  await page.screenshot({ path: file, fullPage: opts.fullPage ?? false });
  console.log(`  ✓ ${name}`);
}

/** Wait until transient toasts are gone so they don't cover controls in the capture. */
async function noToasts(page) {
  for (let i = 0; i < 40; i++) {
    if ((await page.locator('.toast').count()) === 0) return;
    await page.waitForTimeout(200);
  }
}

/** Capture a full desktop page: the window is made tall enough that the sticky sidebar fills the whole frame. */
async function shotTall(page, name, height) {
  await page.setViewportSize({ width: 1440, height });
  await noToasts(page);
  await shot(page, name, { wait: 600 });
  await page.setViewportSize({ width: 1440, height: 900 });
}

async function open(page, hash) {
  await page.goto(`${BASE}/${hash ? `#${hash}` : ''}`, { waitUntil: 'load' });
  await page.locator('main h1').first().waitFor({ timeout: 30_000 });
}

async function waitJob(page, name, timeout = 120_000) {
  const row = page.locator('.job-row', { hasText: name });
  await row.waitFor({ timeout: 30_000 });
  await page.waitForFunction(
    (n) => {
      const rows = [...document.querySelectorAll('.job-row')];
      const r = rows.find((el) => (el.textContent || '').includes(n));
      return r && /^(done|error|cancelled)$/.test(r.getAttribute('data-job-status') || '');
    },
    name,
    { timeout },
  );
  const status = await row.getAttribute('data-job-status');
  if (status !== 'done') throw new Error(`job ${name} did not finish: ${status} (${await row.innerText()})`);
  return row;
}

try {
  // ---- desktop context ------------------------------------------------------------------------------------------
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 1, acceptDownloads: true });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => problems.push(`pageerror: ${e.message}`));
  page.on('console', (m) => {
    if (m.type() === 'error') problems.push(`console.error: ${m.text().slice(0, 200)}`);
  });

  // 1. Transcribe a Persian file manually (bundled pack → balanced), then English with auto-detect.
  await open(page, '/audio');
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('.dropzone input[type=file]').first().setInputFiles([FA, FA2]);
  await waitJob(page, 'fa-scientists.wav');
  await waitJob(page, 'fa-competition.wav');
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Auto', exact: true }).click();
  await page.locator('.dropzone input[type=file]').first().setInputFiles(EN);
  await waitJob(page, 'en-islands.wav');

  // 2. Audio & Video queue with finished jobs.
  await shotTall(page, '02-audio-queue.png', 1150);

  // 3. Studio — transcript editor (Persian, light).
  const faJob = page.locator('.job-row', { hasText: 'fa-scientists.wav' });
  await faJob.getByRole('button', { name: 'Open transcript' }).click();
  await page.locator('.project-title-input').waitFor();
  const projectUrl = page.url();
  await shot(page, '03-studio-transcript.png');

  // 4. Studio — subtitle editor with generated cues.
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Subtitles · / }).click();
  await page.locator('.cue-row').first().waitFor();
  await shot(page, '04-studio-subtitles.png');
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Transcript · / }).click();

  // 5. Projects.
  await open(page, '/projects');
  await page.locator('.project-card').first().waitFor();
  await noToasts(page);
  await shot(page, '05-projects.png', { fullPage: true });

  // 6. Home (with recent projects).
  await open(page, '/');
  await shotTall(page, '01-home-light.png', 1330);

  // 7. Models: install the Persian pack from the bundled preview copy so the page shows an installed pack, then the
  //    full catalog.
  await open(page, '/models');
  const faRow = page.locator('.model-row, .model-card').filter({ hasText: 'Persian' }).first();
  const installBtn = faRow.getByRole('button', { name: /^(Download|Install)$/ });
  if (await installBtn.count()) {
    await installBtn.first().click();
    await page.waitForFunction(() => !document.querySelector('button[aria-busy="true"]'), null, { timeout: 30_000 }).catch(() => undefined);
    await page.waitForTimeout(800);
  }
  await shotTall(page, '06-models.png', 1500);

  // 8. Live microphone (ready state).
  await open(page, '/live');
  await shot(page, '07-live.png', { fullPage: false });

  // 9. Settings (appearance) and Settings → About (developer credit).
  await open(page, '/settings');
  await shot(page, '08-settings.png', { fullPage: false });
  await open(page, '/settings?s=about');
  await shot(page, '18-settings-about.png', { fullPage: false });

  // 10. Privacy & Licenses.
  await open(page, '/privacy');
  await shot(page, '11-privacy.png', { fullPage: false });
  await open(page, '/licenses');
  await shot(page, '12-licenses.png', { fullPage: false });

  // 11. Dark theme: Studio (project) and Home.
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('goftar.settings.v1') || '{}');
    s.theme = 'dark';
    localStorage.setItem('goftar.settings.v1', JSON.stringify(s));
  });
  await page.reload({ waitUntil: 'load' }); // pick up the new settings from localStorage
  await page.goto(projectUrl, { waitUntil: 'load' });
  await page.locator('.project-title-input').waitFor();
  await shot(page, '09-studio-dark.png');
  await open(page, '/');
  await shot(page, '10-home-dark.png', { fullPage: false });

  // 12. Persian interface (RTL) + dark theme: Home and Studio.
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('goftar.settings.v1') || '{}');
    s.theme = 'dark';
    s.uiLang = 'fa';
    s.persianDigits = true;
    localStorage.setItem('goftar.settings.v1', JSON.stringify(s));
  });
  await page.reload({ waitUntil: 'load' });
  await page.goto(projectUrl, { waitUntil: 'load' });
  await page.locator('.project-title-input').waitFor();
  const faView = page.locator('[role="group"][aria-label="مشاهده"]');
  await faView.waitFor({ timeout: 10_000 });
  await faView.getByRole('button', { name: /^زیرنویس · / }).click();
  await page.locator('.cue-row').first().waitFor();
  await shot(page, '13-studio-persian-rtl-dark.png');
  await open(page, '/');
  await shot(page, '14-home-persian-rtl-dark.png', { fullPage: false });
  // Live stage in dark theme (English, then Persian RTL).
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('goftar.settings.v1') || '{}');
    s.uiLang = 'en';
    s.persianDigits = false;
    localStorage.setItem('goftar.settings.v1', JSON.stringify(s));
  });
  await page.reload({ waitUntil: 'load' });
  await open(page, '/live');
  await shot(page, '19-live-dark.png', { fullPage: false });
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('goftar.settings.v1') || '{}');
    s.uiLang = 'fa';
    s.persianDigits = true;
    localStorage.setItem('goftar.settings.v1', JSON.stringify(s));
  });
  await page.reload({ waitUntil: 'load' });
  await open(page, '/live');
  await shot(page, '20-live-persian-rtl-dark.png', { fullPage: false });

  // 13. Video project with the player + subtitle overlay (light theme, English UI).
  await page.evaluate(() => {
    const s = JSON.parse(localStorage.getItem('goftar.settings.v1') || '{}');
    s.theme = 'light';
    s.uiLang = 'en';
    s.persianDigits = false;
    localStorage.setItem('goftar.settings.v1', JSON.stringify(s));
  });
  await page.reload({ waitUntil: 'load' });
  await open(page, '/audio');
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('#av-quality').selectOption('balanced');
  await page.locator('.dropzone input[type=file]').first().setInputFiles(VIDEO);
  const vjob = await waitJob(page, 'video-fa.mp4');
  await vjob.getByRole('button', { name: 'Open transcript' }).click();
  await page.locator('.project-title-input').waitFor();
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Subtitles · / }).click();
  const vid = page.locator('.player-card video');
  await vid.waitFor();
  await page.waitForFunction(() => (document.querySelector('.player-card video')?.readyState ?? 0) >= 2, null, { timeout: 20_000 }).catch(() => undefined);
  await vid.evaluate((v) => {
    v.muted = true;
    v.currentTime = 1.6;
  });
  await page.waitForTimeout(900);
  // Keep the overlay visible on the captured frame: seek to the first cue start.
  await vid.evaluate((v) => {
    v.pause();
    v.currentTime = 1.4;
  });
  await page.waitForTimeout(500);
  await shot(page, '15-studio-video-subtitles.png');
  await ctx.close();

  // ---- mobile context (390×844, touch) --------------------------------------------------------------------------
  const mctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true });
  const m = await mctx.newPage();
  m.on('pageerror', (e) => problems.push(`mobile pageerror: ${e.message}`));
  await open(m, '/');
  await shot(m, '16-mobile-home.png', { fullPage: false });
  await open(m, '/live');
  await shot(m, '21-mobile-live.png', { fullPage: false });
  await open(m, '/');
  await m.getByRole('button', { name: 'Open menu' }).click();
  await m.locator('aside.sidebar.open').waitFor();
  await shot(m, '17-mobile-drawer.png', { fullPage: false });
  await mctx.close();
} catch (err) {
  console.error('screenshot capture failed:', err);
  problems.push(String(err));
} finally {
  await browser.close();
}

if (problems.length) {
  console.error(`\nProblems (${problems.length}):\n  ` + problems.slice(0, 12).join('\n  '));
  process.exitCode = 1;
} else {
  console.log('\nAll screenshots captured without console/page errors.');
}
