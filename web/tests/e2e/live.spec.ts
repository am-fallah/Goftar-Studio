// Live microphone with the real TinyASR streaming engine. Chromium is launched with a fake microphone whose audio
// is the 16-bit PCM copy of the FLEURS Persian clip `fa-scientists` (see playwright.config.ts), looping continuously.
// Test 1 records in Manual Persian with the second pass enabled; test 2 uses auto language detection (TinyLID),
// confirms Persian from speech, and discards the recording.

import fs from 'node:fs';
import { expect, looseText, openApp, pick, reference, setSwitch, test } from './helpers';

test.describe.configure({ mode: 'serial' });

const FA_REF = reference('fa-scientists.wav').raw;

test('live mic, manual Persian: partial text streams, pause/resume, stop runs the second pass, saves a project and downloads WAV', async ({ page }) => {
  await openApp(page, '/live');
  await expect(page.getByRole('heading', { name: 'Live microphone' })).toBeVisible();
  const stage = page.locator('.live-stage');
  await expect(stage.locator('.badge').first()).toHaveText('Ready');
  await expect(stage).toHaveAttribute('data-state', 'idle');

  // Language starts on auto-detect; switch to Manual and keep the Persian-first default selection.
  await expect(page.locator('[role="group"][aria-label="Listening language"]').getByRole('button', { name: 'Auto-detect language', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await pick(page, 'Listening language', 'Manual');
  await expect(page.locator('select[aria-label="Manual"]')).toHaveValue('fa');
  await expect(page.getByRole('switch', { name: 'Second pass when I stop (better accuracy)', exact: true })).toHaveAttribute('aria-checked', 'true');
  await expect(page.locator('aside[aria-label="Transcription options"]')).toContainText('Model: Persian');

  await page.getByRole('button', { name: 'Start recording', exact: true }).click();
  // First use prepares the bundled Persian pack, then the microphone opens and streaming begins.
  await expect(stage).toContainText(/Listening/, { timeout: 120_000 });
  await expect(stage).toHaveAttribute('data-state', 'listening');

  // Partial text appears while recording (the placeholder is replaced by live words).
  const liveText = page.locator('.live-text');
  await expect(liveText).not.toContainText('Your words appear here as you speak.', { timeout: 60_000 });

  // Level meter, waveform and timer react to the real microphone signal.
  await expect.poll(async () => Number(await page.locator('.level-meter').getAttribute('aria-valuenow')), { timeout: 20_000 }).toBeGreaterThan(0);
  await expect(stage.locator('.timer')).not.toHaveText('0:00');
  const barHeights = await page.locator('.waveform span').evaluateAll((els) => els.map((el) => parseFloat((el as HTMLElement).style.height)));
  expect(Math.max(...barHeights)).toBeGreaterThan(12);

  // Wait until the streaming engine has committed at least a few words of the sentence.
  const opening = looseText(FA_REF).split(' ').slice(0, 4).join(' ');
  await expect.poll(async () => looseText(await liveText.innerText()), { timeout: 60_000 }).toContain(opening);
  await expect(page.locator('.live-text p').first()).toBeVisible();

  // Pause: state changes, the partial text stays on screen, the input level falls to zero.
  await stage.getByRole('button', { name: 'Pause', exact: true }).click();
  await expect(stage.locator('.badge').first()).toHaveText('Paused');
  await expect(stage).toHaveAttribute('data-state', 'paused');
  const pausedText = looseText(await liveText.innerText());
  expect(pausedText).toContain(opening);
  await expect.poll(async () => Number(await page.locator('.level-meter').getAttribute('aria-valuenow')), { timeout: 10_000 }).toBe(0);
  // Resuming continues the same recording.
  await stage.getByRole('button', { name: 'Resume', exact: true }).click();
  await expect(stage).toContainText(/Listening/);
  await expect(stage).toHaveAttribute('data-state', 'listening');
  await expect.poll(async () => looseText(await liveText.innerText()), { timeout: 30_000 }).toContain(opening);

  // Give the looped fake microphone a few more seconds so most of the sentence is spoken, then stop.
  await page.waitForTimeout(4500);
  await stage.getByRole('button', { name: 'Stop', exact: true }).click();

  // Finishing → second pass (beam 4) → done.
  await expect(page.getByRole('heading', { name: 'Recording finished' })).toBeVisible({ timeout: 150_000 });
  const doneCard = page.locator('.page .card').first();
  await expect(doneCard).toContainText('Persian');
  const finalText = await page.locator('.live-text').innerText();
  const finalLoose = looseText(finalText);
  // The finished transcript (second pass) matches the FLEURS reference sentence closely.
  for (const chunk of ['دانشمندان', 'انفجار', 'برخورد', 'گسترده']) expect(finalLoose).toContain(chunk);
  // Second pass ran and reports its result.
  await expect(doneCard).toContainText(/Second pass: \d+ segment\(s\) updated in [\d.]+ s|Second pass found no changes\./);

  // The recording is saved to Projects automatically.
  await expect(page.getByText('Transcript saved to Projects.', { exact: false })).toBeVisible({ timeout: 30_000 });
  const openBtn = page.getByRole('button', { name: 'Open transcript', exact: true });
  await expect(openBtn).toBeEnabled();

  // Download the recording as a 16 kHz mono PCM WAV of the spoken duration.
  const [download] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: /^Download recording \(WAV\)/ }).click()]);
  expect(download.suggestedFilename()).toBe('live-recording.wav');
  const wav = fs.readFileSync(await download.path()!);
  expect(wav.subarray(0, 4).toString('latin1')).toBe('RIFF');
  expect(wav.subarray(8, 12).toString('latin1')).toBe('WAVE');
  expect(wav.readUInt16LE(20)).toBe(1); // PCM
  expect(wav.readUInt16LE(22)).toBe(1); // mono
  expect(wav.readUInt32LE(24)).toBe(16000); // sample rate
  expect(wav.readUInt16LE(34)).toBe(16); // bits per sample
  expect(wav.byteLength).toBeGreaterThan(16000 * 2 * 3); // at least three seconds of audio
  // The WAV data chunk matches the declared data size.
  expect(wav.subarray(36, 40).toString('latin1')).toBe('data');
  expect(wav.readUInt32LE(40)).toBe(wav.byteLength - 44);

  // Open the saved transcript: a real Studio project with the same text and a recording source.
  await openBtn.click();
  await expect(page.locator('.project-title-input')).toHaveValue(/^Live recording \d{4}-\d{2}-\d{2} \d{2}-\d{2}$/);
  const projectId = decodeURIComponent(/project\/([^/?#]+)/.exec(page.url())?.[1] ?? '');
  expect(projectId).toMatch(/^prj/);
  const segs = await page.locator('.segment-row textarea.segment-text').evaluateAll((els) => els.map((el) => (el as HTMLTextAreaElement).value));
  expect(segs.length).toBeGreaterThanOrEqual(1);
  for (const chunk of ['دانشمندان', 'انفجار', 'برخورد', 'گسترده']) expect(looseText(segs.join(' '))).toContain(chunk);
  const details = page.locator('section[aria-labelledby="proj-info-title"]');
  await expect(details).toContainText(/Source\s*Live recording \d{4}-\d{2}-\d{2} \d{2}-\d{2}\.wav/);
  await expect(details).toContainText('ContainerWAV');
  await expect(details).toContainText('Persian · Manual');
  await expect(details).toContainText('Stored on this device');

  // Returning to Live shows the same finished result (with its saved project) and "Record again" starts fresh.
  await page.goto('/#/live', { waitUntil: 'load' });
  await expect(page.getByRole('heading', { name: 'Recording finished' })).toBeVisible();
  await expect(page.getByRole('button', { name: 'Open transcript', exact: true })).toBeEnabled();
  await page.getByRole('button', { name: 'Record again', exact: true }).click();
  await expect(page.getByRole('heading', { name: 'Live microphone' })).toBeVisible();
  await expect(page.locator('.live-stage .badge').first()).toHaveText('Ready');
  await expect(page.locator('.live-text')).toHaveText('Live text');

  // Exactly one project was saved for the one recording.
  await page.goto('/#/projects', { waitUntil: 'load' });
  await expect(page.locator('.project-card')).toHaveCount(1);
  await expect(page.locator('.project-card')).toContainText('Live recording ');
});

test('live mic, auto language detection: TinyLID confirms Persian, partial text streams, discard asks first and saves nothing', async ({ page }) => {
  await openApp(page, '/live');
  const stage = page.locator('.live-stage');
  await expect(page.getByRole('heading', { name: 'Live microphone' })).toBeVisible();
  await expect(page.locator('[role="group"][aria-label="Listening language"]').getByRole('button', { name: 'Auto-detect language', exact: true })).toHaveAttribute('aria-pressed', 'true');

  // Turn the second pass off (not needed when discarding, and it keeps the test short).
  await setSwitch(page, 'Second pass when I stop (better accuracy)', false);

  await page.getByRole('button', { name: 'Start recording', exact: true }).click();
  await expect(stage).toContainText(/Listening/, { timeout: 120_000 });

  // TinyLID hears Persian in the speech and the badge shows the guess with its confidence.
  await expect.poll(async () => await stage.innerText(), { timeout: 60_000 }).toMatch(/Persian \d+% · (confirmed|not sure yet)/);
  await expect.poll(async () => await stage.innerText(), { timeout: 60_000 }).toMatch(/Persian \d+% · confirmed/);

  // The detected language's model is selected automatically and partial words stream in Persian.
  const liveText = page.locator('.live-text');
  await expect(liveText).not.toContainText('Your words appear here as you speak.', { timeout: 60_000 });
  const opening = looseText(FA_REF).split(' ').slice(0, 3).join(' ');
  await expect.poll(async () => looseText(await liveText.innerText()), { timeout: 60_000 }).toContain(opening);
  await expect(stage).toContainText('Persian');

  // Discard asks for confirmation; cancelling keeps recording.
  await stage.getByRole('button', { name: 'Discard', exact: true }).click();
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('heading', { name: 'Discard recording?' })).toBeVisible();
  await expect(dialog).toContainText('The recording and its partial transcript will be lost.');
  await dialog.getByRole('button', { name: 'Cancel', exact: true }).click();
  await expect(dialog).toHaveCount(0);
  await expect(stage).toContainText(/Listening/);

  // Confirming the discard stops the microphone, clears the text and returns to the ready state.
  await stage.getByRole('button', { name: 'Discard', exact: true }).click();
  await expect(dialog.getByRole('heading', { name: 'Discard recording?' })).toBeVisible();
  await dialog.getByRole('button', { name: 'Discard', exact: true }).click();
  await expect(dialog).toHaveCount(0);
  await expect(stage.locator('.badge').first()).toHaveText('Ready', { timeout: 20_000 });
  await expect(page.locator('.live-text')).toHaveText('Live text');
  await expect(stage.locator('.timer')).toHaveText('0:00');

  // Nothing was saved by the discarded recording.
  await page.goto('/#/projects', { waitUntil: 'load' });
  await expect(page.getByRole('heading', { name: 'No projects yet' })).toBeVisible();
});
