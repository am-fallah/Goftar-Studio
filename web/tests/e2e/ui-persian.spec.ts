// UI, theming, Persian (RTL) localisation and responsive shell checks — all against the real app in Chromium.
//   - Theme: Dark / Light / System update <html data-theme>, the computed colors, persist in localStorage and survive
//     reloads; "System" follows prefers-color-scheme.
//   - Persian interface: switching the interface language to فارسی flips the shell to RTL (dir="rtl"), translates the
//     navigation and page headings, persists across reloads, and works together with Persian digits (cue numbers) and the
//     display normalisation setting. Switching back restores LTR English.
//   - Mobile viewport (390×844): top bar with the Online/Offline indicator, off-canvas drawer opened from "Open menu" and closed
//     by navigation / backdrop, no horizontal overflow on the main pages.
//   - Privacy and Licenses pages render their content and links.

import { enqueueFiles, expect, GEN, navTo, openApp, openTranscriptFromJob, pick, test, waitForJobSettled } from './helpers';

const SETTINGS_KEY = 'goftar.settings.v1';

async function storedSettings(page: import('@playwright/test').Page): Promise<Record<string, unknown>> {
  return page.evaluate((key) => JSON.parse(localStorage.getItem(key) || '{}'), SETTINGS_KEY);
}

async function bodyBg(page: import('@playwright/test').Page): Promise<string> {
  return page.evaluate(() => getComputedStyle(document.body).backgroundColor);
}

test('theme: Dark / Light / System switch the palette immediately, persist in localStorage and survive reloads', async ({ page }) => {
  await page.emulateMedia({ colorScheme: 'light' });
  await openApp(page, '/settings?s=appearance');
  const html = page.locator('html');
  const themeGroup = page.locator('[role="group"][aria-label="Theme"]');

  // Default theme is "system"; on a light color scheme that renders light.
  await expect(html).toHaveAttribute('data-theme', 'system');
  await expect(themeGroup.getByRole('button', { name: 'System' })).toHaveAttribute('aria-pressed', 'true');
  const lightBg = await bodyBg(page);
  expect(lightBg).toBe('rgb(245, 245, 247)'); // #f5f5f7

  // Dark: attribute, palette and persistence.
  await pick(page, 'Theme', 'Dark');
  await expect(html).toHaveAttribute('data-theme', 'dark');
  await expect(themeGroup.getByRole('button', { name: 'Dark' })).toHaveAttribute('aria-pressed', 'true');
  const darkBg = await bodyBg(page);
  expect(darkBg).toBe('rgb(17, 17, 19)'); // #111113
  expect(darkBg).not.toBe(lightBg);
  expect((await storedSettings(page)).theme).toBe('dark');
  // The text color also flips (light text on a dark background).
  const darkInk = await page.evaluate(() => getComputedStyle(document.body).color);
  expect(darkInk).not.toBe('rgb(0, 0, 0)');

  // Reload: still dark, the control reflects it.
  await page.reload({ waitUntil: 'load' });
  await expect(html).toHaveAttribute('data-theme', 'dark');
  await expect(themeGroup.getByRole('button', { name: 'Dark' })).toHaveAttribute('aria-pressed', 'true');
  expect(await bodyBg(page)).toBe(darkBg);

  // Light: explicit light theme.
  await pick(page, 'Theme', 'Light');
  await expect(html).toHaveAttribute('data-theme', 'light');
  expect((await storedSettings(page)).theme).toBe('light');
  expect(await bodyBg(page)).toBe(lightBg);
  await page.reload({ waitUntil: 'load' });
  await expect(html).toHaveAttribute('data-theme', 'light');
  await expect(themeGroup.getByRole('button', { name: 'Light' })).toHaveAttribute('aria-pressed', 'true');

  // System: follows the OS preference live.
  await pick(page, 'Theme', 'System');
  await expect(html).toHaveAttribute('data-theme', 'system');
  expect((await storedSettings(page)).theme).toBe('system');
  expect(await bodyBg(page)).toBe(lightBg);
  await page.emulateMedia({ colorScheme: 'dark' });
  await expect.poll(() => bodyBg(page)).toBe(darkBg);
  await expect(html).toHaveAttribute('data-theme', 'system');
  await page.emulateMedia({ colorScheme: 'light' });
  await expect.poll(() => bodyBg(page)).toBe(lightBg);

  await page.reload({ waitUntil: 'load' });
  await expect(html).toHaveAttribute('data-theme', 'system');
  expect((await storedSettings(page)).theme).toBe('system');
});

test('Persian interface: RTL shell, translated navigation, Persian digits, persists and switches back cleanly', async ({ page }) => {
  test.setTimeout(180_000);

  // ---- 1. Make a real project first (English UI, manual Persian) so Studio has content to localise ------------------
  const job = await enqueueFiles(page, GEN.micFa, { lang: 'fa', quality: 'balanced', saveMedia: false });
  await expect(job).toContainText('fa-scientists.pcm16.wav');
  expect(await waitForJobSettled(job)).toBe('done');
  const pid = await openTranscriptFromJob(page, job);
  const shell = page.locator('.app-shell');
  await expect(shell).toHaveAttribute('dir', 'ltr');

  // ---- 2. Switch the interface to فارسی -------------------------------------------------------------------------
  await openApp(page, '/settings?s=appearance');
  await pick(page, 'Interface language', 'فارسی');
  await expect(shell).toHaveAttribute('dir', 'rtl');
  await expect(page.locator('html')).toHaveAttribute('lang', 'fa');
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  expect((await storedSettings(page)).uiLang).toBe('fa');
  // Settings page heading and navigation are translated, in the same order.
  await expect(page.locator('main h1').first()).toHaveText('تنظیمات');
  const navLinks = page.locator('aside.sidebar nav a.nav-item');
  await expect(navLinks).toHaveText(['خانه', 'زنده', 'صدا و ویدیو', 'پروژه‌ها', 'مدل‌ها', 'تنظیمات']);
  // The sidebar sits on the right-hand side in RTL: its left edge is to the right of the main column's left edge.
  const geo = await page.evaluate(() => {
    const sb = document.querySelector('aside.sidebar')!.getBoundingClientRect();
    const mc = document.querySelector('.main-col')!.getBoundingClientRect();
    return { sbLeft: sb.left, sbRight: sb.right, mcLeft: mc.left };
  });
  expect(geo.sbLeft).toBeGreaterThanOrEqual(geo.mcLeft);

  // ---- 3. Persian digits + display normalisation are offered on the Text section --------------------------------
  await page.locator('nav.settings-nav a.nav-item', { hasText: 'متن فارسی' }).click();
  await expect(page).toHaveURL(/settings\?s=text/);
  const digitsSwitch = page.getByRole('switch', { name: 'ارقام فارسی', exact: true });
  await expect(digitsSwitch).toBeVisible();
  await expect(digitsSwitch).toHaveAttribute('aria-checked', 'false');
  await digitsSwitch.click();
  await expect(digitsSwitch).toHaveAttribute('aria-checked', 'true');
  await expect(page.getByRole('switch', { name: 'یکسان‌سازی نمایش فارسی', exact: true })).toBeVisible();
  expect((await storedSettings(page)).persianDigits).toBe(true);
  // The setting is display-only: the stored project text is unchanged.
  // (Persian digits are ASCII in storage and only converted when rendering.)
  await expect
    .poll(() =>
      page.evaluate(async (id) => {
        const db = await new Promise<IDBDatabase>((resolve, reject) => {
          const req = indexedDB.open('goftar-projects');
          req.onsuccess = () => resolve(req.result);
          req.onerror = () => reject(req.error);
        });
        const rec = await new Promise<{ segments: Array<{ text: string }> } | undefined>((resolve, reject) => {
          const req = db.transaction('projects', 'readonly').objectStore('projects').get(id);
          req.onsuccess = () => resolve(req.result);
          req.onerror = () => reject(req.error);
        });
        db.close();
        return rec?.segments.map((s) => s.text).join(' ') ?? '';
      }, pid),
    )
    .toContain('دانشمندان');

  // ---- 4. Back in Studio everything is RTL, and the subtitle editor numbers cues with Persian digits ---------------
  await page.goto(`/#/project/${encodeURIComponent(pid)}`, { waitUntil: 'load' });
  await expect(page.locator('.project-title-input')).toBeVisible();
  await expect(shell).toHaveAttribute('dir', 'rtl');
  // View tabs are translated; switch to subtitles.
  const view = page.locator('[role="group"][aria-label="مشاهده"]');
  await expect(view).toBeVisible();
  await view.getByRole('button', { name: /^زیرنویس · / }).click();
  const cueIndex = page.locator('.cue-row .cue-index').first();
  await expect(cueIndex).toBeVisible();
  // One cue → its index is rendered with the Persian digit ۱ (U+06F1).
  await expect(cueIndex).toHaveText('۱');
  const idxText = await cueIndex.innerText();
  expect([...idxText].map((ch) => ch.codePointAt(0))).toEqual([0x06f1]);
  // The cue text itself is right-to-left Persian and shown in the editor.
  await expect(page.locator('.cue-row .cue-text, .cue-row textarea').first()).toHaveValue(/دانشمندان/);

  // ---- 5. Reload keeps the Persian interface and digits --------------------------------------------------------
  await page.reload({ waitUntil: 'load' });
  await expect(shell).toHaveAttribute('dir', 'rtl');
  await expect(page.locator('html')).toHaveAttribute('lang', 'fa');
  // The editor reopens on the transcript tab; switch to subtitles (still in Persian) and the cue number is ۱.
  await view.getByRole('button', { name: /^زیرنویس · / }).click();
  await expect(page.locator('.cue-row .cue-index').first()).toHaveText('۱');

  // ---- 6. Navigating in Persian: Projects and Models headings are translated ------------------------------------
  await navTo(page, 'پروژه‌ها');
  await expect(page.locator('main h1')).toHaveText('متن‌های شما');
  await expect(page.locator('.project-card')).toHaveCount(1);
  await navTo(page, 'مدل‌ها');
  await expect(page.locator('main h1')).toHaveText('بسته‌های زبانی');
  await navTo(page, 'خانه');
  await expect(page.locator('main h1')).toContainText('گفتار به متن');

  // ---- 7. Switch back to English: LTR layout and ASCII cue numbers ---------------------------------------------
  await navTo(page, 'تنظیمات');
  await pick(page, 'زبان رابط کاربری', 'English');
  await expect(shell).toHaveAttribute('dir', 'ltr');
  await expect(page.locator('html')).toHaveAttribute('lang', 'en');
  await expect(page.locator('main h1').first()).toHaveText('Settings');
  expect((await storedSettings(page)).uiLang).toBe('en');
  await navTo(page, 'Projects');
  await expect(page.locator('main h1')).toHaveText('Your transcripts');
  await page.locator('.project-card .project-name').first().click();
  await expect(page.locator('.project-title-input')).toBeVisible();
  // With the English UI, the cue index uses the English digit even though the Persian-digits option is still on.
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Subtitles · / }).click();
  await expect(page.locator('.cue-row .cue-index').first()).toHaveText('1');
});

test('mobile (390×844): top bar, connection indicator, off-canvas drawer navigation, no horizontal overflow', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await openApp(page, '/');

  // Top bar with the brand and the connection indicator is visible; the desktop sidebar is closed (off-screen).
  const topbar = page.locator('.mobile-topbar');
  await expect(topbar).toBeVisible();
  await expect(topbar.locator('.badge')).toHaveText('Online');
  await expect(page.locator('aside.sidebar.open')).toHaveCount(0);
  await expect(page.locator('aside.sidebar')).not.toBeInViewport();

  // No horizontal scrolling on narrow screens.
  const overflowing = () =>
    page.evaluate(() => ({
      scroll: document.documentElement.scrollWidth,
      inner: window.innerWidth,
    }));
  expect((await overflowing()).scroll).toBeLessThanOrEqual((await overflowing()).inner);

  // Open the drawer from "Open menu".
  const openBtn = page.getByRole('button', { name: 'Open menu' });
  await openBtn.click();
  await expect(openBtn).toHaveAttribute('aria-expanded', 'true');
  const drawer = page.locator('aside.sidebar.open');
  await expect(drawer).toBeVisible();
  await expect(drawer).toBeInViewport();
  await expect(page.locator('.drawer-backdrop')).toBeVisible();
  // Every primary destination is listed in the drawer.
  await expect(drawer.locator('nav a.nav-item')).toHaveText(['Home', 'Live', 'Audio & Video', 'Projects', 'Models', 'Settings']);

  // Tapping the backdrop closes the drawer without navigating.
  await page.locator('.drawer-backdrop').click({ position: { x: 360, y: 400 } });
  await expect(page.locator('aside.sidebar.open')).toHaveCount(0);

  // Navigate through the drawer: Models → drawer closes and the page changes.
  await openBtn.click();
  await drawer.locator('nav a.nav-item', { hasText: 'Models' }).click();
  await expect(page.locator('aside.sidebar.open')).toHaveCount(0);
  await expect(page.locator('main h1')).toHaveText('Language packs');
  await expect(page.locator('.model-row, .model-card').first()).toBeVisible();
  expect((await overflowing()).scroll).toBeLessThanOrEqual((await overflowing()).inner);

  // Audio & Video on mobile: the drop zone and options are usable and don't overflow.
  await openBtn.click();
  await drawer.locator('nav a.nav-item', { hasText: 'Audio & Video' }).click();
  await expect(page.locator('main h1')).toHaveText('Transcribe audio & video');
  await expect(page.locator('.dropzone')).toBeVisible();
  await expect(page.locator('.dropzone .btn', { hasText: 'Choose files' })).toBeVisible();
  expect((await overflowing()).scroll).toBeLessThanOrEqual((await overflowing()).inner);

  // Live and Settings and Projects also fit the viewport.
  for (const [label, heading] of [
    ['Live', 'Live microphone'],
    ['Projects', 'Your transcripts'],
    ['Settings', 'Settings'],
  ] as const) {
    await openBtn.click();
    await drawer.locator('nav a.nav-item', { hasText: label }).click();
    await expect(page.locator('aside.sidebar.open')).toHaveCount(0);
    await expect(page.locator('main h1').first()).toContainText(heading);
    const o = await overflowing();
    expect(o.scroll, `${label} overflows horizontally on mobile (${o.scroll} > ${o.inner})`).toBeLessThanOrEqual(o.inner);
  }

  // The quiet footer with Privacy and Licenses links lives in the drawer and works on mobile too.
  await openBtn.click();
  await expect(drawer.locator('.sidebar-meta')).toContainText('Privacy');
  await expect(drawer.locator('.privacy-pill')).toHaveCount(0);
  await drawer.getByRole('link', { name: 'Privacy' }).click();
  await expect(page.locator('aside.sidebar.open')).toHaveCount(0);
  await expect(page.locator('main h1')).toHaveText('What happens to your data');
  await openBtn.click();
  await drawer.getByRole('link', { name: 'Licenses' }).click();
  await expect(page.locator('aside.sidebar.open')).toHaveCount(0);
  await expect(page.locator('main h1')).toHaveText('Licenses & attribution');
  expect((await overflowing()).scroll).toBeLessThanOrEqual((await overflowing()).inner);
});

test('privacy and licenses pages state the local-only guarantees, attribution and license', async ({ page }) => {
  await openApp(page, '/privacy');
  await expect(page.locator('main h1')).toHaveText('What happens to your data');
  const privacy = page.locator('main');
  await expect(privacy).toContainText('There is no Goftar server, no account system, no analytics and no telemetry.');
  await expect(privacy).toContainText('What stays on your device');
  await expect(privacy).toContainText('What is never sent');
  await expect(privacy).toContainText('No Web Speech API or remote speech service is used as a substitute.');
  await expect(privacy).toContainText('Network requests that can happen');
  await expect(privacy).toContainText('Every download is verified against the pinned SHA-256 checksum before it is stored or used.');
  await expect(privacy).toContainText('Checking for language pack updates from the Models page.');
  await expect(privacy).toContainText('Once the app shell and the packs you need are cached, the app works with the network completely disabled.');
  // The sidebar footer links here, and the page links onward to storage settings.
  await expect(page.locator('aside.sidebar .sidebar-meta a', { hasText: 'Privacy' })).toHaveAttribute('href', '#/privacy');
  await expect(page.locator('.privacy-pill')).toHaveCount(0);
  await privacy.locator('a[href="#/settings?s=storage"]').first().click();
  await expect(page.locator('main h1')).toHaveText('Settings');

  // Licenses page.
  await openApp(page, '/licenses');
  await expect(page.locator('main h1')).toHaveText('Licenses & attribution');
  const lic = page.locator('main');
  await expect(lic).toContainText('GNU General Public License v3.0 or later');
  await expect(lic).toContainText('TinyASR');
  await expect(lic).toContainText('39021c5372'); // pinned upstream commit
  await expect(lic).toContainText('7a22af6ecb'); // pinned Hugging Face revision
  await expect(lic).toContainText('FFmpeg WASM core');
  await expect(lic).toContainText('Vazirmatn');
  await expect(lic).toContainText('OFL-1.1');
  // Upstream repository link is an external link with rel=noreferrer.
  const repo = lic.locator('a[href="https://github.com/dkaraush/tinyasr"]').first();
  await expect(repo).toHaveAttribute('rel', 'noreferrer');
  // The page is reachable from the sidebar footer.
  await expect(page.locator('aside.sidebar .sidebar-foot a', { hasText: 'Licenses' })).toHaveAttribute('href', '#/licenses');
});
