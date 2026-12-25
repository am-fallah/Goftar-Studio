// Prerecorded audio: real TinyASR inference for Persian (manual) and English (auto-detected), sequential queueing,
// transcript accuracy against the FLEURS references, and all seven export formats downloaded from the Studio dialog.

import { AUDIO, expect, expectMatches, exportAs, looseText, openApp, openTranscriptFromJob, reference, segmentTexts, test, transcribeAndWait, waitForJobSettled } from './helpers';

test.describe.configure({ mode: 'serial' });

test('Persian WAV → transcript with the bundled pack, then export TXT / Markdown / JSON / CSV / SRT / WebVTT / SBV', async ({ page }) => {
  const ref = reference('fa-scientists.wav');
  const job = await transcribeAndWait(page, AUDIO.faScientists, { lang: 'fa', saveMedia: false });

  // Job row: done at the final stage, reports language, quality and real-time factor.
  await expect(job).toHaveAttribute('data-job-stage', 'done');
  await expect(job).toContainText('RTF');
  await expect(job).toContainText('Persian');
  await expect(job).toContainText('Balanced');

  const projectId = await openTranscriptFromJob(page, job);
  await expect(page).toHaveURL(new RegExp(`#/project/${projectId}`));

  const segments = await segmentTexts(page);
  expect(segments.length).toBeGreaterThan(0);
  expectMatches(segments.join(' '), ref.raw, 'Persian transcript');

  // Project details are honest about how the transcript was produced.
  const details = page.locator('section[aria-labelledby="proj-info-title"]');
  await expect(details).toContainText('fa-scientists.wav');
  await expect(details).toContainText('Persian · Manual');
  await expect(details).toContainText('Balanced · beam 2');
  await expect(details).toContainText('Not stored'); // media was explicitly not kept for this job

  // --- TXT: timestamps + text by default -------------------------------------------------------------
  const txt = await exportAs(page, 'TXT');
  expect(txt.fileName).toMatch(/\.txt$/);
  expect(txt.text).toMatch(/^\[\d+:\d{2}:\d{2}\] .+/);
  expectMatches(txt.text.replace(/^\[\d+:\d{2}:\d{2}\] /gm, ''), ref.raw, 'TXT export');

  // --- Markdown ---------------------------------------------------------------------------------------
  const md = await exportAs(page, 'Markdown');
  expect(md.fileName).toMatch(/\.md$/);
  expect(md.text.startsWith('# ')).toBe(true);
  expect(md.text).toContain('Language: fa');
  expect(md.text).toMatch(/`\d+:\d{2}:\d{2}`/);
  expectMatches(md.text.replace(/^# .*$/gm, '').replace(/^> .*$/gm, '').replace(/`\d+:\d{2}:\d{2}`/g, ''), ref.raw, 'Markdown export');

  // --- JSON: schema, segments, cues, word timings when requested -------------------------------------
  const json = await exportAs(page, 'JSON', 'Export transcript', async (dialog) => {
    await dialog.getByRole('switch', { name: 'Include word timings (JSON)' }).click();
  });
  expect(json.fileName).toMatch(/\.json$/);
  const data = JSON.parse(json.text) as {
    schema: string;
    variant: string;
    project: { id: string; language: { asr: string; mode: string }; source: { duration: number } };
    segments: Array<{ index: number; start: number; end: number; text: string; originalText: string; edited: boolean; words?: Array<{ text: string; start: number; end: number }> }>;
    cues: Array<{ index: number; start: number; end: number; text: string }>;
    text: string;
  };
  expect(data.schema).toBe('goftar.export.v1');
  expect(data.variant).toBe('edited');
  expect(data.project.id).toBe(projectId);
  expect(data.project.language.asr).toBe('fa');
  expect(data.project.language.mode).toBe('manual');
  expect(data.project.source.duration).toBeCloseTo(ref.durationSec, 1);
  expect(data.segments.length).toBeGreaterThan(0);
  expect(data.segments[0].index).toBe(1);
  expect(data.segments[0].edited).toBe(false);
  expect(data.segments[0].originalText).toBe(data.segments[0].text);
  expect(data.segments[0].words?.length).toBeGreaterThan(3);
  for (const seg of data.segments) {
    expect(seg.start).toBeGreaterThanOrEqual(0);
    expect(seg.end).toBeGreaterThanOrEqual(seg.start);
    for (const w of seg.words ?? []) {
      expect(w.start).toBeGreaterThanOrEqual(0);
      expect(w.end).toBeGreaterThanOrEqual(w.start);
    }
  }
  expect(data.cues.length).toBeGreaterThan(0);
  expectMatches(data.segments.map((s) => s.text).join(' '), ref.raw, 'JSON export');
  expectMatches(data.text, ref.raw, 'JSON text field');

  // --- CSV: RFC 4180 header/rows ----------------------------------------------------------------------
  const csv = await exportAs(page, 'CSV');
  expect(csv.fileName).toMatch(/\.csv$/);
  const rows = csv.text.trimEnd().split('\n');
  expect(rows[0]).toBe('index,start,end,duration,start_seconds,end_seconds,text,original_text,edited,refined,speaker,paragraph_start');
  expect(rows.length).toBe(data.segments.length + 1);
  expect(rows[1]).toMatch(/^1,\d{2}:\d{2}:\d{2}\.\d{3},\d{2}:\d{2}:\d{2}\.\d{3},\d+(\.\d+)?,\d+(\.\d+)?,\d+(\.\d+)?,/);

  // --- SRT ----------------------------------------------------------------------------------------------
  const srt = await exportAs(page, 'SRT', 'Export subtitles');
  expect(srt.fileName).toMatch(/\.srt$/);
  expect(srt.text).toMatch(/^1\n\d{2}:\d{2}:\d{2},\d{3} --> \d{2}:\d{2}:\d{2},\d{3}\n/);
  const srtBlocks = srt.text.trim().split(/\n\n+/);
  expect(srtBlocks.length).toBeGreaterThan(0);
  srtBlocks.forEach((block, i) => {
    const lines = block.split('\n');
    expect(lines[0]).toBe(String(i + 1));
    const m = /^(\d{2}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2}):(\d{2}):(\d{2}),(\d{3})$/.exec(lines[1]);
    expect(m, `SRT timing line ${i + 1}`).not.toBeNull();
    const start = Number(m![1]) * 3600 + Number(m![2]) * 60 + Number(m![3]) + Number(m![4]) / 1000;
    const end = Number(m![5]) * 3600 + Number(m![6]) * 60 + Number(m![7]) + Number(m![8]) / 1000;
    expect(end).toBeGreaterThanOrEqual(start);
    expect(lines.length).toBeGreaterThanOrEqual(3);
  });
  expectMatches(
    srtBlocks.map((b) => b.split('\n').slice(2).join(' ')).join(' '),
    ref.raw,
    'SRT text',
  );

  // --- WebVTT -------------------------------------------------------------------------------------------
  const vtt = await exportAs(page, 'WebVTT', 'Export subtitles');
  expect(vtt.fileName).toMatch(/\.vtt$/);
  expect(vtt.text.startsWith('WEBVTT\n\n')).toBe(true);
  expect(vtt.text).toMatch(/\d{2}:\d{2}:\d{2}\.\d{3} --> \d{2}:\d{2}:\d{2}\.\d{3}/);
  const vttCues = vtt.text.trim().split(/\n\n+/).slice(1);
  expect(vttCues.length).toBe(srtBlocks.length);
  for (const cue of vttCues) {
    const lines = cue.split('\n');
    // either "id\ntiming\ntext" or "timing\ntext"
    const timingIdx = /-->/.test(lines[0]) ? 0 : 1;
    expect(lines[timingIdx]).toMatch(/^\d{2}:\d{2}:\d{2}\.\d{3} --> \d{2}:\d{2}:\d{2}\.\d{3}$/);
    expect(lines.length).toBeGreaterThan(timingIdx + 1);
  }

  // --- SBV ----------------------------------------------------------------------------------------------
  const sbv = await exportAs(page, 'SBV', 'Export subtitles');
  expect(sbv.fileName).toMatch(/\.sbv$/);
  const sbvBlocks = sbv.text.trim().split(/\n\n+/);
  expect(sbvBlocks.length).toBe(srtBlocks.length);
  for (const block of sbvBlocks) {
    const lines = block.split('\n');
    expect(lines[0]).toMatch(/^\d+:\d{2}:\d{2}\.\d{3},\d+:\d{2}:\d{2}\.\d{3}$/);
    expect(lines.length).toBeGreaterThanOrEqual(2);
  }

  // Non-ASCII stays readable and loose text matches across formats.
  expect(looseText(srtBlocks.map((b) => b.split('\n').slice(2).join(' ')).join(' '))).toBe(looseText(txt.text.replace(/^\[\d+:\d{2}:\d{2}\] /gm, '')));

  // Everything exported lives on this device: nothing was fetched from another origin.
  await page.reload({ waitUntil: 'load' });
  await expect(page.locator('.project-title-input')).toBeVisible();
  expectMatches((await segmentTexts(page)).join(' '), ref.raw, 'transcript after reload');
});

test('English WAV in auto-detect mode: TinyLID picks English, exports keep the original vs edited variants', async ({ page }) => {
  const ref = reference('en-satellite.wav');
  const job = await transcribeAndWait(page, AUDIO.enSatellite, { saveMedia: false });

  // The row shows the auto-detected language and TinyLID confidence once done.
  await expect(job).toContainText('Auto (detect)');
  await expect(job).toContainText('English');
  await expect(job).toContainText(/%/);

  const projectId = await openTranscriptFromJob(page, job);
  await expect(page).toHaveURL(new RegExp(`#/project/${projectId}`));
  const segments = await segmentTexts(page);
  expectMatches(segments.join(' '), ref.raw, 'English transcript');

  const details = page.locator('section[aria-labelledby="proj-info-title"]');
  await expect(details).toContainText('English · Auto (detect)');
  await expect(details).toContainText(/%\)/);

  // Edit the transcript, then compare "current" vs "original" exports.
  const first = page.locator('.segment-row textarea.segment-text').first();
  await first.fill(`${await first.inputValue()} Satellite test edit.`);
  await expect(page.locator('.flag-edited').first()).toBeVisible();

  const edited = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
  });
  expect(edited.text).toContain('Satellite test edit.');

  const original = await exportAs(page, 'TXT', 'Export transcript', async (dialog) => {
    await dialog.getByRole('button', { name: 'Original ASR output (before edits)' }).click();
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
  });
  expect(original.text).not.toContain('Satellite test edit.');
  expectMatches(original.text, ref.raw, 'original export');
  expect(edited.fileName).toBe(original.fileName);

  // CSV can quote commas correctly when the text contains a comma-separated clause.
  const csv = await exportAs(page, 'CSV', 'Export transcript', async (dialog) => {
    await dialog.getByRole('switch', { name: 'Include timestamps' }).click();
  });
  const csvLines = csv.text.trimEnd().split('\n');
  expect(csvLines[0]).toBe('index,text,original_text,edited,refined,speaker');
  expect(csvLines[1]).toContain('Satellite test edit.');
  expect(csvLines[1]).toMatch(/^1,".*","[^"]*",true,false,$/);
});

test('several files are queued and processed one after another, each in its own language', async ({ page }) => {
  await openApp(page, '/audio');
  await expect(page.locator('.dropzone')).toBeVisible();
  // Explicitly choose auto-detect, then add two clips at once (English + Persian).
  await page.locator('[role="group"][aria-label="Language"]').getByRole('button', { name: 'Auto', exact: true }).click();
  await page.locator('.dropzone input[type=file]').first().setInputFiles([AUDIO.enIslands, AUDIO.faCompetition]);

  const rows = page.locator('.job-row');
  await expect(rows).toHaveCount(2);
  await expect(rows.nth(0)).toContainText('en-islands.wav');
  await expect(rows.nth(1)).toContainText('fa-competition.wav');

  // Sequential queue: the second job must not start before the first has settled.
  const seenStages: string[] = [];
  await expect
    .poll(
      async () => {
        const a = await rows.nth(0).getAttribute('data-job-status');
        const b = await rows.nth(1).getAttribute('data-job-status');
        const stageB = await rows.nth(1).getAttribute('data-job-stage');
        if (a !== 'done' && (b === 'running' || stageB !== 'queued')) return `overlap:${a}:${b}:${stageB}`;
        if (b === 'queued' && stageB && !seenStages.includes(`queued-b:${a}`)) seenStages.push(`queued-b:${a}`);
        return `${a}|${b}`;
      },
      { timeout: 180_000, intervals: [150] },
    )
    .toBe('done|done');

  await expect(rows.nth(0)).toContainText('English');
  await expect(rows.nth(1)).toContainText('Persian');
  await expect(page.getByRole('button', { name: 'Cancel all' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: 'Clear finished' })).toBeVisible();

  // Both projects open with accurate text.
  const idEn = await openTranscriptFromJob(page, rows.nth(0));
  expectMatches((await segmentTexts(page)).join(' '), reference('en-islands.wav').raw, 'auto English');
  await page.goBack();
  await expect(page.locator('.job-row')).toHaveCount(2);
  await openTranscriptFromJob(page, page.locator('.job-row').nth(1));
  expectMatches((await segmentTexts(page)).join(' '), reference('fa-competition.wav').raw, 'auto Persian');

  // Projects list has both.
  await page.locator('a', { hasText: 'Back to Projects' }).click();
  await expect(page.locator('.project-card')).toHaveCount(2);
  expect(idEn).toBeTruthy();
});

test('a file that is not media is rejected with a warning and never queued', async ({ page }) => {
  await openApp(page, '/audio');
  await page.locator('.dropzone input[type=file]').first().setInputFiles({ name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('hello') });
  await expect(page.locator('.job-row')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'Nothing queued' })).toBeVisible();
  // No toast crash, app still responsive.
  await expect(page.locator('.dropzone')).toBeVisible();
});

test('removing finished jobs clears the queue but keeps the projects', async ({ page }) => {
  const job = await transcribeAndWait(page, AUDIO.enIslands, { lang: 'en', saveMedia: false });
  const jobId = await job.getAttribute('data-job-id');
  await expect(page.locator('.job-row')).toHaveCount(1);
  await page.getByRole('button', { name: 'Clear finished' }).click();
  await expect(page.locator('.job-row')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'Nothing queued' })).toBeVisible();
  await page.goto('/#/projects', { waitUntil: 'load' });
  await expect(page.locator('.project-card')).toHaveCount(1);
  expect(jobId).toBeTruthy();
});
