// Local projects: rename (Studio + card menu), duplicate, search, sort, JSON export/import round-trip with
// collision handling, delete, delete-all, and re-transcription replacing a project's transcript.

import fs from 'node:fs';
import { AUDIO, expect, expectMatches, openTranscriptFromJob, reference, segmentTexts, test, transcribeAndWait, waitSaved } from './helpers';

test.describe.configure({ mode: 'serial' });

async function goProjects(page: import('@playwright/test').Page): Promise<void> {
  await page.goto('/#/projects', { waitUntil: 'load' });
  await expect(page.locator('main h1')).toHaveText('Your transcripts');
}

async function cardNames(page: import('@playwright/test').Page): Promise<string[]> {
  return page.locator('.project-card .project-name').evaluateAll((els) => els.map((el) => (el.textContent ?? '').trim()));
}

async function cardMenu(page: import('@playwright/test').Page, name: string, item: string): Promise<void> {
  await page.getByRole('button', { name: `Project options: ${name}`, exact: true }).click();
  await page.getByRole('menuitem', { name: item, exact: true }).click();
}

test('rename in Studio and from the card menu, duplicate, search, empty search state and sorting', async ({ page }) => {
  // Two real transcriptions → two projects named after their source files.
  await transcribeAndWait(page, AUDIO.enIslands, { lang: 'en', saveMedia: false });
  await page.goto('/#/audio', { waitUntil: 'load' });
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('.dropzone input[type=file]').first().setInputFiles(AUDIO.faScientists);
  const job = page.locator('.job-row', { hasText: 'fa-scientists.wav' });
  await expect(job).toHaveAttribute('data-job-status', 'done', { timeout: 120_000 });
  await openTranscriptFromJob(page, job);

  // Rename inside Studio: the title input updates the project (autosaved).
  const title = page.locator('.project-title-input');
  await expect(title).toHaveValue('fa-scientists');
  await title.fill('My Persian talk');
  await title.press('Enter');
  await waitSaved(page);
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('.project-title-input')).toHaveValue('My Persian talk');

  // Back on the Projects page both projects are listed.
  await page.getByRole('link', { name: 'Back to Projects' }).click();
  await expect(page.locator('main h1')).toHaveText('Your transcripts');
  await expect(page.locator('.project-card')).toHaveCount(2);
  expect((await cardNames(page)).sort()).toEqual(['My Persian talk', 'en-islands']);

  // Search filters by name and snippet; a miss shows the "No results" state with a working "Clear search".
  const search = page.getByRole('searchbox', { name: 'Search projects…' });
  await search.fill('persian');
  await expect(page.locator('.project-card')).toHaveCount(1);
  await expect(page.locator('.project-card .project-name')).toHaveText('My Persian talk');
  await search.fill('indian ocean'); // matches the English transcript snippet
  await expect(page.locator('.project-card')).toHaveCount(1);
  await expect(page.locator('.project-card .project-name')).toHaveText('en-islands');
  await search.fill('zzz-no-such-project');
  await expect(page.locator('.project-card')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'No results' })).toBeVisible();
  await page.getByRole('button', { name: 'Clear search' }).click();
  await expect(page.locator('.project-card')).toHaveCount(2);
  await expect(search).toHaveValue('');

  // Sorting by name (localeCompare, ascending) and by duration (longest first).
  const sort = page.getByRole('combobox', { name: 'Sort by' });
  await sort.selectOption('name');
  await expect.poll(() => cardNames(page)).toEqual(['en-islands', 'My Persian talk']);
  await sort.selectOption('duration');
  // fa-scientists is 6.60 s, en-islands is 4.44 s.
  await expect.poll(() => cardNames(page)).toEqual(['My Persian talk', 'en-islands']);
  await sort.selectOption('created');
  await expect.poll(() => cardNames(page)).toEqual(['My Persian talk', 'en-islands']);

  // Rename from the card menu.
  await cardMenu(page, 'en-islands', 'Rename');
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('heading', { name: 'Rename project' })).toBeVisible();
  await dialog.locator('#rename-project-input').fill('Islands interview');
  await dialog.getByRole('button', { name: 'Save' }).click();
  await expect(dialog).toHaveCount(0);
  await expect.poll(() => cardNames(page)).toEqual(['My Persian talk', 'Islands interview']);

  // Duplicate from the card menu: a "(copy)" project with its own id, 3 cards in total.
  await cardMenu(page, 'Islands interview', 'Duplicate');
  await expect(page.locator('.project-card')).toHaveCount(3);
  await expect.poll(async () => (await cardNames(page)).sort()).toEqual(['Islands interview', 'Islands interview (copy)', 'My Persian talk']);
  const ids = await page.locator('.project-card').evaluateAll((els) => els.map((el) => el.getAttribute('data-project-id')));
  expect(new Set(ids).size).toBe(3);

  // The copy opens as an independent project with the same transcript.
  await page.locator('.project-card', { hasText: 'Islands interview (copy)' }).getByRole('link', { name: 'Open' }).click();
  await expect(page.locator('.project-title-input')).toHaveValue('Islands interview (copy)');
  expectMatches((await segmentTexts(page)).join(' '), reference('en-islands.wav').raw, 'duplicated transcript');
});

test('export a project as JSON, delete it, import the file back (fresh id on collision), reject bad files, delete all', async ({ page }) => {
  const job = await transcribeAndWait(page, AUDIO.enSatellite, { lang: 'en', saveMedia: false });
  await openTranscriptFromJob(page, job);
  // Add a manual edit so the exported file carries user work.
  const area = page.locator('.segment-row textarea.segment-text').first();
  await area.fill(`${await area.inputValue()} Exported note.`);
  await waitSaved(page);

  await goProjects(page);
  await expect(page.locator('.project-card')).toHaveCount(1);
  const [download] = await Promise.all([page.waitForEvent('download'), cardMenu(page, 'en-satellite', 'Export')]);
  const downloadPath = await download.path();
  expect(download.suggestedFilename()).toBe('en-satellite.goftar.json');
  const exportedText = fs.readFileSync(downloadPath!, 'utf8');
  const exported = JSON.parse(exportedText) as {
    schema: string;
    mediaIncluded: boolean;
    project: { id: string; name: string; segments: Array<{ text: string; originalText: string; edited: boolean }>; source: { persisted: boolean; mediaKey?: string }; originalSegments: unknown[] };
  };
  expect(exported.schema).toBe('goftar.project.v1');
  expect(exported.mediaIncluded).toBe(false);
  expect(exported.project.name).toBe('en-satellite');
  expect(exported.project.source.persisted).toBe(false);
  expect(exported.project.source.mediaKey).toBeUndefined();
  expect(exported.project.segments[0].text).toContain('Exported note.');
  expect(exported.project.segments[0].edited).toBe(true);
  expect(exported.project.originalSegments.length).toBe(exported.project.segments.length);
  const originalId = exported.project.id;

  // Delete the project: confirm dialog, then the empty state.
  await cardMenu(page, 'en-satellite', 'Delete');
  const confirm = page.getByRole('dialog');
  await expect(confirm.getByRole('heading', { name: 'Delete project?' })).toBeVisible();
  await confirm.getByRole('button', { name: 'Delete', exact: true }).click();
  await expect(confirm).toHaveCount(0);
  await expect(page.locator('.project-card')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'No projects yet' })).toBeVisible();

  // Import the exported file: lands in the opened project with edits intact.
  const importInput = page.locator('input[type=file][accept*="json"]');
  await importInput.setInputFiles({ name: 'en-satellite.goftar.json', mimeType: 'application/json', buffer: Buffer.from(exportedText) });
  await expect(page.locator('.project-title-input')).toHaveValue('en-satellite');
  await expect(page.locator('.segment-row textarea.segment-text').first()).toHaveValue(exported.project.segments[0].text);
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(1);
  // Same id restored because the original was deleted.
  expect(decodeURIComponent(/project\/([^/?#]+)/.exec(page.url())?.[1] ?? '')).toBe(originalId);

  // Importing the same file again while it exists creates a copy with a fresh id instead of overwriting.
  await goProjects(page);
  await expect(page.locator('.project-card')).toHaveCount(1);
  await importInput.setInputFiles({ name: 'en-satellite.goftar.json', mimeType: 'application/json', buffer: Buffer.from(exportedText) });
  await expect(page.locator('.project-title-input')).toHaveValue('en-satellite');
  const secondId = decodeURIComponent(/project\/([^/?#]+)/.exec(page.url())?.[1] ?? '');
  expect(secondId).not.toBe(originalId);
  await goProjects(page);
  await expect(page.locator('.project-card')).toHaveCount(2);
  const ids = await page.locator('.project-card').evaluateAll((els) => els.map((el) => el.getAttribute('data-project-id')));
  expect(ids.sort()).toEqual([originalId, secondId].sort());

  // A file that is not a Goftar project is rejected and nothing changes.
  await importInput.setInputFiles({ name: 'broken.json', mimeType: 'application/json', buffer: Buffer.from('{"hello":"world"}') });
  await expect(page.getByText(/^Import failed/)).toBeVisible();
  await expect(page.locator('.project-card')).toHaveCount(2);

  // The copy is independent: editing it does not touch the first project.
  await page.locator(`.project-card[data-project-id="${secondId}"] .project-name`).click();
  await expect(page.locator('.project-title-input')).toHaveValue('en-satellite');
  const area2 = page.locator('.segment-row textarea.segment-text').first();
  await area2.fill('Only in the copy.');
  await waitSaved(page);
  await page.getByRole('link', { name: 'Back to Projects' }).click();
  await page.locator(`.project-card[data-project-id="${originalId}"] .project-name`).click();
  await expect(page.locator('.segment-row textarea.segment-text').first()).toHaveValue(exported.project.segments[0].text);

  // Delete all projects (installed models and settings stay, but nothing else is here).
  await goProjects(page);
  await page.getByRole('button', { name: 'Delete all projects' }).click();
  const clear = page.getByRole('dialog');
  await expect(clear.getByRole('heading', { name: 'Delete all projects?' })).toBeVisible();
  await clear.getByRole('button', { name: 'Delete all projects' }).click();
  await expect(page.locator('.project-card')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'No projects yet' })).toBeVisible();
  await page.reload({ waitUntil: 'load' });
  await expect(page.getByRole('heading', { name: 'No projects yet' })).toBeVisible();
});

test('re-transcribe replaces a project transcript with a different file, language and quality', async ({ page }) => {
  const enRef = reference('en-satellite.wav');
  const faRef = reference('fa-competition.wav');
  const job = await transcribeAndWait(page, AUDIO.enSatellite, { lang: 'en', saveMedia: false });
  const projectId = await openTranscriptFromJob(page, job);
  expectMatches((await segmentTexts(page)).join(' '), enRef.raw, 'initial English transcript');

  // Memorise the first timing for an "interrupted" recovery check below.
  const [chooser] = await Promise.all([page.waitForEvent('filechooser'), page.getByRole('button', { name: 'Re-transcribe…' }).click()]);
  await chooser.setFiles(AUDIO.faCompetition);

  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('heading', { name: 'Re-transcribe with different settings?' })).toBeVisible();
  await expect(dialog).toContainText('fa-competition.wav');
  // The dialog starts from the project's settings (Manual / en); switch to Persian and the fast quality mode.
  await dialog.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await dialog.locator('select[aria-label="Manual"]').selectOption('fa');
  await dialog.locator('#re-quality').selectOption('fast');
  await dialog.getByRole('button', { name: 'Replace transcript' }).click();
  await expect(dialog).toHaveCount(0);

  // Progress card, then the replacement finishes; the project id is unchanged.
  await expect(page.getByText(/Re-transcribing “fa-competition.wav”/)).toBeVisible();
  await expect(page.getByText('Transcript replaced.', { exact: true })).toBeVisible({ timeout: 120_000 });
  await expect(page.getByText(/Re-transcribing “fa-competition.wav”/)).toHaveCount(0);
  await expect(page.locator('.project-title-input')).toHaveValue('en-satellite'); // the project name is kept
  expect(decodeURIComponent(/project\/([^/?#]+)/.exec(page.url())?.[1] ?? '')).toBe(projectId);

  const updated = (await segmentTexts(page)).join(' ');
  expectMatches(updated, faRef.raw, 're-transcribed Persian transcript');
  expect(updated).not.toContain('satellite');
  await waitSaved(page);

  // Project details reflect the new source, language and quality.
  const details = page.locator('section[aria-labelledby="proj-info-title"]');
  await expect(details).toContainText('fa-competition.wav');
  await expect(details).toContainText('Persian · Manual');
  await expect(details).toContainText('Fast · beam 1');

  // Survives reload; exactly one project exists (nothing duplicated).
  await page.reload({ waitUntil: 'load' });
  expectMatches((await segmentTexts(page)).join(' '), faRef.raw, 're-transcribed transcript after reload');
  await goProjects(page);
  await expect(page.locator('.project-card')).toHaveCount(1);

  // Cancelling a re-transcription keeps the previous transcript.
  await page.locator('.project-card .project-name').click();
  const [chooser2] = await Promise.all([page.waitForEvent('filechooser'), page.getByRole('button', { name: 'Re-transcribe…' }).click()]);
  await chooser2.setFiles(AUDIO.enSatellite);
  const dialog2 = page.getByRole('dialog');
  await dialog2.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Manual', exact: true }).click();
  await dialog2.locator('select[aria-label="Manual"]').selectOption('en');
  await dialog2.locator('#re-quality').selectOption('accurate');
  await dialog2.getByRole('button', { name: 'Replace transcript' }).click();
  const status = page.locator('[role="status"][aria-live="polite"]');
  await expect(status).toBeVisible();
  await status.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByText('Re-transcription cancelled. The previous transcript was kept.', { exact: true })).toBeVisible();
  await expect(status).toHaveCount(0);
  expectMatches((await segmentTexts(page)).join(' '), faRef.raw, 'transcript after cancelled re-transcription');
});
