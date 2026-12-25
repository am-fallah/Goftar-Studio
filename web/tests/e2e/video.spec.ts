// Video transcription with the real engine and the local ffmpeg.wasm fallback:
//   - MP4 (H.264 + AAC) is decoded natively by the browser; with "Save source media" on, the project keeps the video and
//     the Studio player shows the video with a subtitle overlay in the Subtitles tab.
//   - MKV is not decodable by the browser, so it must go through the bundled ffmpeg.wasm core (no network: everything is
//     served from the preview build). The project details record the FFmpeg fallback.
//   - A two-audio-track MKV (track 0: silence tagged "eng", track 1: Persian speech tagged "fas"): "Inspect tracks" opens
//     the audio-track picker; choosing track 1 transcribes the Persian speech, and the job uses the selected track.

import { expect, expectMatches, GEN, looseText, openApp, openTranscriptFromJob, pick, reference, segmentTexts, test, transcribeAndWait } from './helpers';

// The reference text of the FLEURS sentence (the model writes «گفته‌ی» joined with U+06CC where FLEURS uses ZWNJ,
// so transcripts are compared loosely with a small edit-distance tolerance).
const FA_RAW = reference('fa-scientists.wav').raw;

test('video: MP4 decodes natively with playback and subtitle overlay; MKV uses the local FFmpeg fallback', async ({ page }) => {
  test.setTimeout(300_000);

  // ---- 1. MP4 ------------------------------------------------------------------------------------------------
  const job = await transcribeAndWait(page, GEN.videoMp4, { lang: 'fa', quality: 'balanced', saveMedia: true });
  await expect(job).toContainText('video-fa.mp4');
  await expect(job).toContainText('Persian');
  const pid = await openTranscriptFromJob(page, job);
  expect(pid).toMatch(/^prj/);
  expectMatches((await segmentTexts(page)).join(' '), FA_RAW, 'MP4 video transcript');

  // The transcript is stored as a video project decoded natively (no FFmpeg fallback), with its media saved locally.
  const details = page.locator('section[aria-labelledby="proj-info-title"]');
  await expect(details).toContainText('Container' + 'MP4');
  await expect(details).not.toContainText('FFmpeg fallback');
  await expect(details).toContainText('Stored on this device');

  // Playback: the Studio player renders a <video> element backed by the stored OPFS media.
  const player = page.locator('.player-card');
  await expect(player).toBeVisible();
  const video = player.locator('video');
  await expect(video).toBeVisible();
  await expect.poll(async () => video.evaluate((v) => (v as HTMLVideoElement).readyState), { timeout: 15_000 }).toBeGreaterThanOrEqual(1);
  expect(await video.evaluate((v) => (v as HTMLVideoElement).duration)).toBeGreaterThan(6);

  // Subtitles tab: while the video plays, the text of the active cue is overlaid on the frame.
  const view = page.locator('[role="group"][aria-label="View"]');
  await view.getByRole('button', { name: /^Subtitles · \d+$/ }).click();
  await video.evaluate((v) => {
    (v as HTMLVideoElement).muted = true;
  });
  const play = player.getByRole('button', { name: /^Play$|^Pause$/ }).first();
  await play.click();
  // Playback advances the video time and the overlay follows the active cue (the cue starts at the first word).
  await expect.poll(async () => video.evaluate((v) => (v as HTMLVideoElement).currentTime), { timeout: 10_000 }).toBeGreaterThan(0.2);
  await expect.poll(async () => (await player.locator('.player-media').innerText()).trim(), { timeout: 10_000 }).toContain('دانشمندان');
  const overlay = (await player.locator('.player-media').innerText()).trim();
  expect(overlay).toContain('انفجار');
  // The overlay is the active cue only (not the whole transcript).
  expect(overlay.split(' ').length).toBeLessThanOrEqual(11);
  await play.click();
  await expect(play).toHaveAttribute('aria-label', 'Play');

  // ---- 2. MKV → FFmpeg fallback --------------------------------------------------------------------------------
  await openApp(page, '/audio');
  await expect(page.locator('.dropzone')).toBeVisible();
  await pick(page, 'Language', 'Manual');
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('#av-quality').selectOption('balanced');
  // No network for external hosts: the ffmpeg core is bundled and served from the preview build itself.
  const external: string[] = [];
  const onRequest = (req: import('@playwright/test').Request) => {
    const u = new URL(req.url());
    if (u.protocol.startsWith('http') && u.hostname !== '127.0.0.1' && u.hostname !== 'localhost') external.push(req.url());
  };
  page.on('request', onRequest);
  await page.locator('.dropzone input[type=file]').first().setInputFiles(GEN.videoMkv);
  const mkvJob = page.locator('.job-row', { hasText: 'video-fa.mkv' });
  await expect(mkvJob).toHaveCount(1);
  await expect(mkvJob).toHaveAttribute('data-job-status', 'running', { timeout: 15_000 });
  // While the fallback runs the row passes through the FFmpeg stages (probe / extract) or at least finishes through them.
  const status = await (async () => {
    await expect(mkvJob).toHaveAttribute('data-job-status', /^(done|error|cancelled)$/, { timeout: 240_000 });
    return mkvJob.getAttribute('data-job-status');
  })();
  page.off('request', onRequest);
  expect(status, await mkvJob.innerText()).toBe('done');
  expect(external).toEqual([]);
  const mkvPid = await openTranscriptFromJob(page, mkvJob);
  expect(mkvPid).not.toBe(pid);
  expectMatches((await segmentTexts(page)).join(' '), FA_RAW, 'MKV video transcript');
  const mkvDetails = page.locator('section[aria-labelledby="proj-info-title"]');
  // The project records that the audio was extracted with the FFmpeg fallback from an MKV container.
  await expect(mkvDetails).toContainText('Container' + 'MKV · FFmpeg fallback');
  await expect(mkvDetails).toContainText('MediaStored on this device');
  await expect(mkvDetails).toContainText('Persian · Manual');
  // The project is listed as a video project in Projects.
  await page.getByRole('link', { name: 'Back to Projects' }).click();
  const mkvCard = page.locator(`.project-card[data-project-id="${mkvPid}"]`);
  await expect(mkvCard).toContainText('Video');
  await expect(mkvCard.locator('.project-name')).toHaveText('video-fa');
  await expect(mkvCard).toContainText('دانشمندان');
});

test('two-track MKV: "Inspect tracks" lists both audio tracks and transcribes the selected Persian track', async ({ page }) => {
  test.setTimeout(300_000);
  await openApp(page, '/audio');
  await pick(page, 'Language', 'Manual');
  await page.locator('select[aria-label="Manual"]').selectOption('fa');
  await page.locator('#av-quality').selectOption('balanced');

  // "Inspect tracks" probes the container with the local FFmpeg core and opens the track picker.
  const inspect = page.locator('.dropzone input[type=file]').nth(1);
  await inspect.setInputFiles(GEN.meetingMkv);
  const dialog = page.getByRole('dialog', { name: 'Choose an audio track' });
  await expect(dialog).toBeVisible({ timeout: 120_000 });
  await expect(dialog).toContainText('“meeting-2tracks.mkv” contains 2 audio tracks. Choose which one to transcribe.');
  const group = dialog.locator('[role="radiogroup"][aria-label="Audio track"]');
  const radios = group.locator('input[type=radio]');
  await expect(radios).toHaveCount(2);
  // Track 0: the default AAC track, silence tagged eng. Track 1: the Persian speech tagged fas.
  await expect(group.locator('label').nth(0)).toContainText(/Track 0 · aac · Default track/);
  await expect(group.locator('label').nth(0)).toContainText('eng');
  await expect(group.locator('label').nth(1)).toContainText(/Track 1 · aac/);
  await expect(group.locator('label').nth(1)).toContainText('fas');
  // A track is selectable; the default selection is the first track.
  await expect(radios.nth(0)).toBeChecked();

  // Choose the Persian speech track (1) and add the file.
  await group.locator('label').nth(1).click();
  await expect(radios.nth(1)).toBeChecked();
  await dialog.getByRole('button', { name: 'Add file' }).click();
  await expect(dialog).toHaveCount(0);

  const job = page.locator('.job-row').first();
  await expect(job).toContainText('meeting-2tracks.mkv');
  await expect(job).toHaveAttribute('data-job-status', /^(done|error|cancelled)$/, { timeout: 240_000 });
  expect(await job.getAttribute('data-job-status'), await job.innerText()).toBe('done');
  await openTranscriptFromJob(page, job);
  // The selected track holds the Persian sentence (track 0 was silence and would have produced no words).
  expectMatches((await segmentTexts(page)).join(' '), FA_RAW, 'two-track MKV transcript');
  expect(looseText((await segmentTexts(page)).join(' '))).toContain('دانشمندان');
  await expect(page.locator('section[aria-labelledby="proj-info-title"]')).toContainText('FFmpeg fallback');
});

test('cancelling the track picker adds nothing to the queue', async ({ page }) => {
  test.setTimeout(120_000);
  await openApp(page, '/audio');
  const inspect = page.locator('.dropzone input[type=file]').nth(1);
  await inspect.setInputFiles(GEN.meetingMkv);
  const dialog = page.getByRole('dialog', { name: 'Choose an audio track' });
  await expect(dialog).toBeVisible({ timeout: 120_000 });
  await dialog.getByRole('button', { name: 'Cancel', exact: true }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page.locator('.job-row')).toHaveCount(0);
  await expect(page.getByRole('heading', { name: 'Nothing queued' })).toBeVisible();
});
