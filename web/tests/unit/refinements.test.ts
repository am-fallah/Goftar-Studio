// Unit tests for the Final Refinement pass: developer attribution, copy policy (no em dashes in UI strings,
// no promotional privacy badges) and the refined Graphite live recording stage. Real UI behaviour and recording
// state transitions are exercised end-to-end in tests/e2e (live.spec.ts, refinements.spec.ts).

import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { persianDictionary, translate } from '../../src/lib/i18n';

const root = process.cwd();
const read = (rel: string): string => readFileSync(join(root, rel), 'utf8');
const fa = persianDictionary();

describe('developer attribution', () => {
  const NAME = 'AmirMohammad Fallah';
  const EMAIL = 'a.m.fallah@aol.com';

  it('is recorded in package metadata', () => {
    const pkg = JSON.parse(read('package.json')) as { author?: string; description: string };
    expect(pkg.author).toBe(`${NAME} <${EMAIL}>`);
    expect(pkg.description).not.toMatch(/[—–]/);
    expect(read('index.html')).toContain('<meta name="author" content="AmirMohammad Fallah" />');
    expect(JSON.parse(read('public/manifest.webmanifest')).description).not.toMatch(/[—–]/);
  });

  it('is shown discreetly in Settings → About with a clickable mailto link', () => {
    const settings = read('src/pages/Settings.tsx');
    expect(settings).toContain("{t('Developer')}");
    expect(settings).toContain(NAME);
    expect(settings).toContain(`href="mailto:${EMAIL}"`);
    // The credit lives in Settings → About, not in the sidebar or page headers.
    expect(read('src/App.tsx')).not.toContain(EMAIL);
    expect(read('src/App.tsx')).not.toContain(NAME);
    expect(settings).not.toContain(`mailto:${EMAIL}`.repeat(2));
  });

  it('is present in the README, NOTICE and the shipped legal notice copy', () => {
    for (const file of ['README.md', 'NOTICE', 'public/legal/NOTICE.txt']) {
      const text = read(file);
      expect(text, file).toContain(NAME);
      expect(text, file).toContain(EMAIL);
    }
    expect(read('NOTICE')).toBe(read('public/legal/NOTICE.txt'));
  });

  it('keeps all upstream TinyASR, FFmpeg and third-party attribution intact', () => {
    for (const file of ['README.md', 'NOTICE', 'public/legal/NOTICE.txt', 'docs/licensing.md']) {
      const text = read(file);
      expect(text, file).toContain('TinyASR');
      expect(text, file).toContain('dkaraush');
      expect(text, file).toContain('FFmpeg');
      expect(text, file).toContain('GPL-3.0-or-later');
    }
    expect(read('NOTICE')).toContain('Vazirmatn');
    expect(read('NOTICE')).toContain('License: SIL Open Font License 1.1');
    expect(read('NOTICE')).toContain('39021c5372df3d311c9968583c60331e03ab097b');
    expect(read('NOTICE')).toContain('7a22af6ecb5b28aab96afb92be6b528b079a4d7d');
  });

  it('has a Persian label for the developer row', () => {
    expect(translate('fa', 'Developer')).toBe('توسعه‌دهنده');
  });
});

describe('English/Persian copy policy', () => {
  it('uses no em dashes in any dictionary key or Persian value', () => {
    const offenders = Object.entries(fa).filter(([k, v]) => k.includes('—') || v.includes('—'));
    expect(offenders).toEqual([]);
  });

  it('uses en dashes only for the A–Z sort range label, never as sentence punctuation', () => {
    const offenders = Object.entries(fa).filter(([k, v]) => (k.includes('–') && !/\bA–Z\b/.test(k)) || (v.includes('–') && !v.includes('الف–ی')));
    expect(offenders).toEqual([]);
  });

  it('uses no double spaces or control whitespace in dictionary keys', () => {
    for (const key of Object.keys(fa)) {
      expect(/[\n\t]/.test(key), `control whitespace in key ${JSON.stringify(key)}`).toBe(false);
      expect(/ {2}/.test(key), `double space in key ${JSON.stringify(key)}`).toBe(false);
    }
  });

  it('removes the old promotional privacy copy and keeps the neutral, factual wording', () => {
    expect(fa['100% on-device']).toBeUndefined();
    expect(fa['Nothing leaves this browser.']).toBeUndefined();
    expect(fa['Your audio never leaves this browser.']).toBeUndefined();
    expect(fa['What happens to your data']).toBe('داده‌های شما چه می‌شود؟');
    expect(fa['Best-effort']).toBe('تلاش حداکثری');
    expect(fa['best-effort']).toBe('تلاش حداکثری');
    expect(fa['Best-effort']).not.toContain('بهترین‌تلاش');
  });

  it('has Persian translations for the model update interface and privacy additions', () => {
    const keys = [
      'Model updates',
      'Check for updates',
      'Checking for updates…',
      'Last checked: {time}',
      'Upstream revision {sha}',
      'Latest commit: {title}',
      'Never checked',
      'Update all',
      'Updating…',
      'Update available',
      'Up to date',
      'Requires app update',
      'Update',
      'Restore previous',
      'Installed revision {sha}',
      'Latest revision {sha}',
      'All installed models match the latest upstream revision.',
      '{n} compatible update(s) available.',
      '{n} update(s) need a newer TinyASR runtime than this app includes and were not installed.',
      'An active transcription is using the models. Stop it before updating.',
      'Updates are disabled in Offline / local mode.',
      'Offline. Updates can be checked when a connection is available.',
      'Update check failed',
      'Update failed',
      'This revision requires a newer TinyASR runtime than this app includes.',
      'Previous version restored.',
      'The installed pack failed verification. The previous version was restored.',
      'After the app is loaded, it only uses the network when you ask it to:',
      'Checking for language pack updates from the Models page. This contacts Hugging Face for the repository revision and file list, then downloads the packs you choose to update. Audio, transcripts and project data are never included, and the check never runs on its own.',
      'Those hosts see a request for a file or the repository metadata only when you download a pack or check for updates, as with any download.',
    ];
    for (const key of keys) {
      expect(fa[key], key).toBeTruthy();
      expect(fa[key], key).not.toBe(key);
    }
    expect(translate('fa', 'Update available')).toBe('به‌روزرسانی موجود');
  });

  it('uses the concise vocabulary placeholder everywhere', () => {
    for (const file of ['src/pages/Live.tsx', 'src/pages/AudioVideo.tsx', 'src/pages/Studio.tsx']) {
      const src = read(file);
      expect(src, file).toContain("t('Names, titles or topics (optional)')");
      expect(src, file).not.toContain('TinyASR should expect');
    }
    expect(fa['Names, titles or topics (optional)']).toBe('نام‌ها، عنوان‌ها یا موضوع‌ها (اختیاری)');
  });
});

describe('privacy badges removed', () => {
  it('has no privacy pill markup or styles left', () => {
    expect(read('src/App.tsx')).not.toContain('privacy-pill');
    expect(read('src/styles.css')).not.toContain('.privacy-pill');
    expect(read('src/pages/Home.tsx')).not.toContain('privacy-pill');
  });

  it('shows a quiet Privacy / Licenses footer in the sidebar and no promotional claims', () => {
    const app = read('src/App.tsx');
    expect(app).toContain('sidebar-meta');
    expect(app).toContain("t('Privacy')");
    expect(app).toContain("t('Licenses')");
    expect(app).not.toContain('100% on-device');
    expect(app).not.toContain('Nothing leaves this browser');
    expect(app).not.toContain('never leaves');
    expect(read('src/pages/Home.tsx')).not.toContain('never leaves');
  });

  it('keeps the Privacy page with accurate, contextual information including model update checks', () => {
    const privacy = read('src/pages/Privacy.tsx');
    expect(privacy).toContain("t('What happens to your data')");
    expect(privacy).toContain("t('Network requests that can happen')");
    expect(privacy).toContain('Checking for language pack updates from the Models page.');
    expect(privacy).toContain('Once the app shell and the packs you need are cached, the app works with the network completely disabled.');
  });
});

describe('refined Graphite live recording stage', () => {
  const live = read('src/pages/Live.tsx');

  it('uses an integrated waveform directly inside the stage (no nested waveform container)', () => {
    expect(live).not.toContain('waveform-well');
    expect(read('src/styles.css')).not.toContain('.waveform-well');
    const stageStart = live.indexOf('className={`live-stage');
    const controls = live.indexOf('className="live-controls"', stageStart);
    const waveform = live.indexOf('<div className="waveform"', stageStart);
    expect(stageStart).toBeGreaterThan(-1);
    expect(waveform).toBeGreaterThan(stageStart);
    expect(waveform).toBeLessThan(controls);
    // The waveform is a direct child of the stage (no wrapper div between the level block and the waveform).
    const liveLevel = live.indexOf('<div className="live-level">', stageStart);
    const between = live.slice(stageStart, waveform);
    expect(between).toContain('live-stage-head');
    // Waveform sits between the status head and the input level, directly in the stage.
    expect(waveform).toBeLessThan(liveLevel);
    expect(liveLevel).toBeLessThan(controls);
    // No wrapper element opens between the end of the head block and the waveform.
    const tail = between.slice(between.lastIndexOf('</div>') + '</div>'.length).trim();
    expect(tail).toBe('');
  });

  it('exposes explicit recording states on the stage and renders distinct state content', () => {
    expect(live).toContain('data-state={live.status}');
    expect(live).toContain("is-live");
    expect(live).toContain("is-paused");
    expect(live).toContain("is-processing");
    expect(live).toContain("data-state={live.status}");
    expect(live).toContain('data-state="done"');
    // Ready, listening, paused, stopping, refining, error badges are all rendered.
    for (const badge of ["t('Ready')", "t('Listening…')", "t('Listening: speak now')", "t('Paused')", "t('Finishing…')", "t('Refining transcript…')", "t('Error')"]) {
      expect(live).toContain(badge);
    }
  });

  it('uses the Graphite blue rounded-rectangle start button and reserves red for active recording', () => {
    const css = read('src/styles.css');
    const record = css.slice(css.indexOf('.btn-record {'), css.indexOf('.btn-record:hover'));
    expect(record).toContain('border-radius: 11px');
    expect(record).toContain('var(--accent)');
    expect(record).not.toContain('var(--rec)');
    expect(css).toContain('background: var(--rec)');
    expect(live).toContain('className="rec-dot"');
    expect(live).toContain('variant="danger"');
    expect(live).toContain('variant="record"');
    expect(live).toContain("t('Start recording')");
    // Red is never used as the start/record button background or as the page accent.
    expect(css).not.toMatch(/\.btn-record[^}]*--rec/);
  });

  it('keeps a localized atmospheric gradient only on the stage and a gradient input meter', () => {
    const css = read('src/styles.css');
    const stageStart = css.indexOf('.live-stage {');
    const stageBlock = css.slice(stageStart, css.indexOf('.live-stage-head', stageStart));
    expect(stageBlock).toContain('radial-gradient');
    expect(stageBlock).toContain('var(--accent)');
    expect(stageBlock).toContain('border-radius: 20px');
    const meterStart = css.indexOf('.level-meter {');
    const meterBlock = css.slice(meterStart, css.indexOf('.live-controls {', meterStart));
    expect(meterBlock).toContain('linear-gradient(90deg, var(--good), var(--accent) 62%, var(--warn) 86%, var(--bad))');
    expect(css).toContain("html[dir='rtl'] .level-meter > div");
    expect(css).toContain('.waveform[data-state=\'paused\']');
    expect(css).toContain('.live-stage.is-processing .waveform');
    expect(css).toContain('@keyframes waveformBreathe');
  });

  it('keeps the vocabulary placeholder readable and untruncated by design', () => {
    expect(live).toContain("placeholder={t('Names, titles or topics (optional)')}");
    expect(live).toContain("title={t('Names, titles or topics (optional)')}");
    const css = read('src/styles.css');
    expect(css).toMatch(/\.input::placeholder\s*\{[^}]*text-overflow:\s*ellipsis/);
    expect(css).toMatch(/\.input::placeholder\s*\{[^}]*white-space:\s*nowrap/);
  });

  it('removes the em dash from internal live project names', () => {
    expect(live).toContain('`Live recording ${stamp}`');
    expect(live).not.toContain('Live recording —');
    expect(live).toContain("t('No speech recognized')}");
  });
});
