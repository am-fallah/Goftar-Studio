// Studio editors: non-destructive transcript editing (Edited flag, autosave, original vs edited exports, find &
// replace, restore, speakers) and the subtitle editor (auto-generated cues → custom cues → SRT/offset/regenerate).

import {
  AUDIO,
  expect,
  exportAs,
  openTranscriptFromJob,
  cueTexts,
  FA_SCIENTISTS_ASR,
  segmentTexts,
  test,
  transcribeAndWait,
  waitSaved,
  type ExportResult,
} from './helpers';

test.describe.configure({ mode: 'serial' });

function srtTimes(srt: string): Array<{ start: number; end: number; text: string }> {
  return srt
    .trim()
    .split(/\n\n+/)
    .map((block) => {
      const lines = block.split('\n');
      const m = /^(\d{2}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2}):(\d{2}):(\d{2}),(\d{3})$/.exec(lines[1]);
      if (!m) throw new Error(`bad SRT block: ${block}`);
      return {
        start: Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3]) + Number(m[4]) / 1000,
        end: Number(m[5]) * 3600 + Number(m[6]) * 60 + Number(m[7]) + Number(m[8]) / 1000,
        text: lines.slice(2).join('\n'),
      };
    });
}

async function startPersianProject(page: import('@playwright/test').Page): Promise<string[]> {
  const job = await transcribeAndWait(page, AUDIO.faScientists, { lang: 'fa', saveMedia: false });
  await openTranscriptFromJob(page, job);
  const before = await segmentTexts(page);
  expect(before).toEqual([FA_SCIENTISTS_ASR]);
  return before;
}

test('editing a segment is non-destructive, autosaved, survives reload, and exports expose original vs edited', async ({ page }) => {
  const before = await startPersianProject(page);
  await waitSaved(page);

  const area = page.locator('.segment-row textarea.segment-text').first();
  const editedText = `${before[0]} — ویرایش آزمایشی`;
  await area.fill(editedText);
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(1);
  await expect(page.locator('.segment-row .flag-approx')).toHaveCount(1); // timing becomes approximate after edits
  await waitSaved(page);

  // Autosave: survives a full reload.
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('.segment-row textarea.segment-text').first()).toHaveValue(editedText);
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(1);
  await waitSaved(page);

  // The counters in the header reflect the edit.
  await expect(page.locator('.editor-toolstrip')).toContainText('1 Edited');

  // Exports: current transcript carries the edit; the original variant is the untouched ASR output.
  const toggleTimestampsOff = async (dialog: import('@playwright/test').Locator) => {
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
  };
  const edited = await exportAs(page, 'TXT', 'Export transcript', toggleTimestampsOff);
  expect(edited.text.trim()).toBe(editedText);

  const original = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.getByRole('button', { name: 'Original ASR output (before edits)' }).click();
    await toggleTimestampsOff(dialog);
  });
  expect(original.text.trim()).toBe(FA_SCIENTISTS_ASR);
  expect(edited.text).not.toBe(original.text);

  // JSON carries both the edited text and the original, and marks the segment.
  const json = await exportAs(page, 'JSON');
  const data = JSON.parse(json.text) as { variant: string; segments: Array<{ text: string; originalText: string; edited: boolean; timing: string }> };
  expect(data.variant).toBe('edited');
  expect(data.segments[0].text).toBe(editedText);
  expect(data.segments[0].originalText).toBe(FA_SCIENTISTS_ASR);
  expect(data.segments[0].edited).toBe(true);
  expect(data.segments[0].timing).toBe('approx');

  const jsonOriginal = await exportAs(page, 'JSON', 'Export transcript', async (dialog) => {
    await dialog.getByRole('button', { name: 'Original ASR output (before edits)' }).click();
  });
  const dataOriginal = JSON.parse(jsonOriginal.text) as { variant: string; segments: Array<{ text: string; edited?: boolean }> };
  expect(dataOriginal.variant).toBe('original');
  expect(dataOriginal.segments[0].text).toBe(FA_SCIENTISTS_ASR);
  expect(dataOriginal.segments[0].edited).toBeUndefined();

  // A custom file name is honoured (and sanitised).
  const named = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.locator('#export-basename').fill('my report: draft 1');
    await toggleTimestampsOff(dialog);
  });
  expect(named.fileName).toBe('my report_ draft 1.txt'); // ":" replaced by "_" by sanitizeFileName

  // "Restore original" returns the segment to the untouched ASR text and exact timing.
  const row = page.locator('.segment-row').first();
  await row.click();
  await row.getByRole('button', { name: 'Restore original' }).click();
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(0);
  await expect(page.locator('.segment-row .flag-approx')).toHaveCount(0);
  await expect(area).toHaveValue(FA_SCIENTISTS_ASR);
  await waitSaved(page);
});

test('find & replace edits every matching segment and keeps the original for restoration', async ({ page }) => {
  await startPersianProject(page);

  await page.getByRole('button', { name: 'Find & replace' }).click();
  await page.getByRole('textbox', { name: 'Find…' }).fill('بسیار');
  await page.getByRole('textbox', { name: 'Replace with…' }).fill('خیلی');
  await page.getByRole('button', { name: 'Replace all' }).click();

  const after = await segmentTexts(page);
  expect(after.join(' ')).toContain('خیلی');
  expect(after.join(' ')).not.toContain('بسیار');
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(1);

  // Replacing with the identical text again counts as unedited (it matches the original again).
  await page.getByRole('textbox', { name: 'Find…' }).fill('خیلی');
  await page.getByRole('textbox', { name: 'Replace with…' }).fill('بسیار');
  await page.getByRole('button', { name: 'Replace all' }).click();
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(0);
  expect((await segmentTexts(page)).join(' ')).toBe(FA_SCIENTISTS_ASR);

  // A search term that does not occur changes nothing.
  await page.getByRole('textbox', { name: 'Find…' }).fill('ناموجود-xyz');
  await page.getByRole('button', { name: 'Replace all' }).click();
  expect((await segmentTexts(page)).join(' ')).toBe(FA_SCIENTISTS_ASR);
  await expect(page.locator('.segment-row .flag-edited')).toHaveCount(0);
});

test('speaker labels are editable, exported in text formats and kept out of subtitles', async ({ page }) => {
  await startPersianProject(page);
  const row = page.locator('.segment-row').first();
  await row.click();
  await row.getByRole('button', { name: '+ Speaker' }).click();
  const input = row.getByPlaceholder('Speaker name…');
  await input.fill('گوینده ۱');
  await input.press('Enter');
  await expect(row.locator('.speaker-chip')).toHaveText('گوینده ۱');
  await waitSaved(page);

  // TXT (timestamps off): "Speaker: text".
  const txt = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
  });
  expect(txt.text.trim()).toBe(`گوینده ۱: ${FA_SCIENTISTS_ASR}`);

  // TXT without speakers.
  const noSpeakers = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
    await dialog.getByRole('switch', { name: 'Include speakers' }).click();
  });
  expect(noSpeakers.text.trim()).toBe(FA_SCIENTISTS_ASR);

  // Markdown with speakers + timestamps.
  const md = await exportAs(page, 'Markdown');
  expect(md.text).toContain('**گوینده ۱** `');

  // SRT never contains speaker prefixes.
  const srt = await exportAs(page, 'SRT', 'Export subtitles');
  expect(srt.text).not.toContain('گوینده ۱');

  // CSV has the speaker column filled for the first row.
  const csv = await exportAs(page, 'CSV');
  const lines = csv.text.trimEnd().split('\n');
  expect(lines[0].split(',').at(-2)).toBe('speaker');
  expect(lines[1].endsWith(',گوینده ۱,true')).toBe(true);
});

test('subtitle editor: auto cues → edit cue + offset → custom cues drive SRT/WebVTT/SBV → regenerate', async ({ page }) => {
  await startPersianProject(page);
  await waitSaved(page);

  const baseline: ExportResult = await exportAs(page, 'SRT', 'Export subtitles');
  // Automatic cues wrap at 42 characters per line and fit in one 2-line cue.
  const AUTO_CUE_TEXT = 'به گفتهی دانشمندان، انفجار ناشی از این\nبرخورد بسیار گسترده بود.';
  const baseCues = srtTimes(baseline.text);
  expect(baseCues.length).toBe(1);
  expect(baseCues[0].text).toBe(AUTO_CUE_TEXT);

  // Switch to the Subtitles tab.
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Subtitles · 1$/ }).click();
  const cueToolbar = page.locator('.cue-toolbar');
  await expect(cueToolbar).toContainText('Auto-generated from the transcript');
  await expect(page.locator('.cue-row')).toHaveCount(1);
  await expect(page.locator('.cue-row textarea.cue-text')).toHaveValue(AUTO_CUE_TEXT);

  // Editing a cue switches to custom cues.
  const cue = page.locator('.cue-row').first();
  const customLine = 'خط اول زیرنویس\nخط دوم';
  await cue.locator('textarea.cue-text').fill(customLine);
  await expect(cueToolbar).toContainText('Customized');
  await expect(cueToolbar.getByRole('button', { name: 'Regenerate from transcript' })).toBeVisible();
  await expect(cueToolbar.getByRole('button', { name: 'Reset to automatic' })).toBeVisible();

  // Insert a cue after and delete it again.
  await cue.getByRole('button', { name: 'Insert cue after' }).click();
  await expect(page.locator('.cue-row')).toHaveCount(2);
  await page.locator('.cue-row').nth(1).getByRole('button', { name: 'Delete cue' }).click();
  await expect(page.locator('.cue-row')).toHaveCount(1);

  // Global offset: +2 s moves subtitles later (applied on export).
  const offsetInput = page.locator('.cue-field', { hasText: 'Global offset (s)' }).locator('input');
  await offsetInput.fill('2');
  await offsetInput.blur();
  await expect(page.getByText('Positive values move subtitles later. Applied on export when enabled.')).toBeVisible();
  await waitSaved(page);

  // Custom cues are reflected in SRT / WebVTT / SBV; offset is applied by default.
  const srt = await exportAs(page, 'SRT', 'Export subtitles');
  const shifted = srtTimes(srt.text);
  expect(shifted.length).toBe(1);
  expect(shifted[0].text).toBe(customLine);
  expect(shifted[0].start).toBeCloseTo(baseCues[0].start + 2, 2);
  expect(shifted[0].end).toBeCloseTo(baseCues[0].end + 2, 2);

  const vtt = await exportAs(page, 'WebVTT', 'Export subtitles');
  expect(vtt.text).toContain('خط اول زیرنویس\nخط دوم');
  const sbv = await exportAs(page, 'SBV', 'Export subtitles');
  expect(sbv.text).toContain('خط اول زیرنویس\nخط دوم');

  // Without the offset, timings are the unshifted custom cues.
  const unshifted = srtTimes(
    (
      await exportAs(page, 'SRT', 'Export subtitles', async (dialog) => {
        await dialog.getByRole('switch', { name: 'Apply global subtitle offset' }).click();
      })
    ).text,
  );
  expect(unshifted[0].start).toBeCloseTo(baseCues[0].start, 2);

  // The original variant ignores custom cues: the JSON export built from the untouched transcript carries cues
  // generated from that original text (the subtitle-only export dialog always uses the current transcript).
  const originalJson = await exportAs(page, 'JSON', 'Export transcript', async (dialog) => {
    await dialog.getByRole('button', { name: 'Original ASR output (before edits)' }).click();
  });
  const originalData = JSON.parse(originalJson.text) as { variant: string; cues: Array<{ text: string }> };
  expect(originalData.variant).toBe('original');
  expect(originalData.cues[0].text).toBe(AUTO_CUE_TEXT);

  // Persistence across reload: custom cues and the offset are still there.
  await page.reload({ waitUntil: 'load' });
  await page.locator('[role="group"][aria-label="View"]').getByRole('button', { name: /^Subtitles · 1$/ }).click();
  await expect(page.locator('.cue-toolbar')).toContainText('Customized');
  await expect(page.locator('.cue-row textarea.cue-text')).toHaveValue(customLine);
  await expect(offsetInput).toHaveValue('2');

  // Regenerate from transcript → back to automatic cues, custom edits gone.
  await page.locator('.cue-toolbar').getByRole('button', { name: 'Regenerate from transcript' }).click();
  const confirm = page.getByRole('dialog');
  await expect(confirm.getByRole('heading', { name: 'Regenerate cues?' })).toBeVisible();
  await confirm.getByRole('button', { name: 'Regenerate', exact: true }).click();
  await expect(page.locator('.cue-toolbar')).toContainText('Auto-generated from the transcript');
  await expect(page.locator('.cue-row textarea.cue-text')).toHaveValue(AUTO_CUE_TEXT);
  await expect(page.locator('.cue-toolbar').getByRole('button', { name: 'Regenerate from transcript' })).toHaveCount(0);
  await waitSaved(page);

  // And the export goes back to the automatic cue text (offset is still 2 s).
  const again = srtTimes((await exportAs(page, 'SRT', 'Export subtitles')).text);
  expect(again[0].text).toBe(AUTO_CUE_TEXT);
  expect(again[0].start).toBeCloseTo(baseCues[0].start + 2, 2);
});

test('subtitle cue settings reshape automatic cues, never overwrite custom cues, and survive in JSON export', async ({ page }) => {
  await startPersianProject(page);
  const views = page.locator('[role="group"][aria-label="View"]');
  await views.getByRole('button', { name: /^Subtitles · 1$/ }).click();
  const toolbar = page.locator('.cue-toolbar');
  await expect(toolbar).toContainText('Auto-generated from the transcript');
  await expect(page.getByText('Cues are generated automatically from the transcript. Editing any cue switches to custom cues so your subtitle work is never lost.')).toBeVisible();

  // Changing a setting while cues are automatic regenerates them; the list stays automatic.
  const maxChars = page.locator('.cue-field', { hasText: 'Max characters per line' }).locator('input');
  await maxChars.fill('14');
  await maxChars.blur();
  await expect(toolbar).toContainText('Auto-generated from the transcript');
  await expect(views.getByRole('button', { name: /^Subtitles · 1$/ })).toHaveCount(0);
  const count = await page.locator('.cue-row').count();
  expect(count).toBeGreaterThan(1); // 42 characters per line no longer fit a single cue: the sentence is split

  // Every line respects the new limit (a single word may overflow it, so allow a small margin).
  const autoTexts = await cueTexts(page);
  for (const t of autoTexts) {
    for (const line of t.split('\n')) expect([...line].length).toBeLessThanOrEqual(14 + 4);
  }
  await waitSaved(page);

  // Header tab count reflects the regenerated cue list.
  await expect(views.getByRole('button', { name: new RegExp(`^Subtitles · ${count}$`) })).toBeVisible();

  // Editing one cue makes the list custom and tells the user settings no longer overwrite it...
  const firstCue = page.locator('.cue-row textarea.cue-text').first();
  const editedFirst = `${autoTexts[0]} (دستی)`;
  await firstCue.fill(editedFirst);
  await expect(toolbar).toContainText('Customized');
  await expect(page.getByText('Settings changes do not overwrite custom cues.', { exact: false })).toBeVisible();

  // ...and indeed, changing the setting again leaves the custom cue list untouched.
  await maxChars.fill('40');
  await maxChars.blur();
  await expect(toolbar).toContainText('Customized');
  await expect(page.locator('.cue-row')).toHaveCount(count);
  expect(await cueTexts(page)).toEqual([editedFirst, ...autoTexts.slice(1)]);
  await waitSaved(page);

  const customJson = JSON.parse((await exportAs(page, 'JSON')).text) as { cues: Array<{ index: number; start: number; end: number; text: string }> };
  expect(customJson.cues.length).toBe(count);
  expect(customJson.cues[0].index).toBe(1);
  expect(customJson.cues[0].text).toBe(editedFirst);
  for (let i = 1; i < customJson.cues.length; i++) {
    expect(customJson.cues[i].index).toBe(i + 1);
    expect(customJson.cues[i].start).toBeGreaterThanOrEqual(customJson.cues[i - 1].start - 0.001);
    expect(customJson.cues[i].end).toBeGreaterThan(customJson.cues[i].start);
  }

  // Settings are project state: maxChars=40 is kept after a reload and used again once cues are reset to automatic.
  await page.reload({ waitUntil: 'load' });
  await views.getByRole('button', { name: new RegExp(`^Subtitles · ${count}$`) }).click();
  await expect(page.locator('.cue-toolbar')).toContainText('Customized');
  await expect(maxChars).toHaveValue('40');
  await page.locator('.cue-toolbar').getByRole('button', { name: 'Reset to automatic' }).click();
  await expect(page.getByRole('dialog').getByRole('heading', { name: 'Regenerate cues?' })).toBeVisible();
  await page.getByRole('dialog').getByRole('button', { name: 'Regenerate', exact: true }).click();
  await expect(page.locator('.cue-toolbar')).toContainText('Auto-generated from the transcript');
  await expect.poll(() => page.locator('.cue-row').count()).toBeLessThan(count);
  expect((await cueTexts(page)).join(' ')).not.toContain('(دستی)');
  await waitSaved(page);

  const autoJson = JSON.parse((await exportAs(page, 'JSON')).text) as { cues: Array<{ index: number; start: number; end: number; text: string }> };
  expect(autoJson.cues.length).toBeGreaterThanOrEqual(1);
  expect(autoJson.cues.length).toBeLessThan(count);
  for (let i = 1; i < autoJson.cues.length; i++) expect(autoJson.cues[i].end).toBeGreaterThan(autoJson.cues[i].start);
});
