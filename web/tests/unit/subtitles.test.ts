// Unit tests: word-timed subtitle cue generation, manual cue edits and SRT / WebVTT / SBV serializers.

import { describe, expect, it } from 'vitest';
import { DEFAULT_CUE_SETTINGS, type Cue, type CueSettings, type Segment, type Word } from '../../src/lib/types';
import {
  buildCues,
  customizeCues,
  deleteCueAt,
  editCue,
  formatSbv,
  formatSbvTimestamp,
  formatSrt,
  formatVtt,
  insertCueAfter,
  normalizeCueTimings,
  shiftCues,
  wrapCueLines,
} from '../../src/lib/text/subtitles';

function word(text: string, start: number, end: number, join = false): Word {
  return join ? { text, start, end, join: true } : { text, start, end };
}

function seg(words: Word[], id = 's1'): Segment {
  const start = words[0]?.start ?? 0;
  const end = words[words.length - 1]?.end ?? 0;
  return {
    id,
    start,
    end,
    text: words.map((w) => w.text).join(' '),
    words,
    edited: false,
    originalText: words.map((w) => w.text).join(' '),
    originalStart: start,
    originalEnd: end,
    timing: 'exact',
  };
}

const base: CueSettings = { maxChars: 42, maxLines: 2, maxDuration: 7, minDuration: 0.8, hold: 0.35 };

describe('wrapCueLines', () => {
  it('keeps short text on one line and normalizes whitespace', () => {
    expect(wrapCueLines('  سلام   دنیا ', 42, 2)).toBe('سلام دنیا');
    expect(wrapCueLines('', 42, 2)).toBe('');
  });
  it('wraps at word boundaries within maxChars', () => {
    const out = wrapCueLines('one two three four five six', 10, 3);
    const lines = out.split('\n');
    expect(lines).toEqual(['one two', 'three four', 'five six']);
    for (const l of lines) expect(l.length).toBeLessThanOrEqual(10);
  });
  it('balances words across maxLines instead of growing beyond it', () => {
    const out = wrapCueLines('aaa bbb ccc', 4, 2);
    expect(out.split('\n').length).toBe(2);
    expect(out.replace(/\s+/g, ' ')).toBe('aaa bbb ccc');
  });
  it('returns a single long word unchanged when maxLines is 1', () => {
    expect(wrapCueLines('supercalifragilistic', 4, 1)).toBe('supercalifragilistic');
  });
});

describe('buildCues', () => {
  it('returns no cues for empty input or whitespace-only segments without words', () => {
    expect(buildCues([], base)).toEqual([]);
    const textOnly: Segment = { ...seg([word('x', 0, 1)]), words: [], text: '   ' };
    expect(buildCues([textOnly], base)).toEqual([]);
  });

  it('splits long speech at the maximum cue duration and never overlaps', () => {
    // 12 words, 0.9 s each: 0.0–10.8 s
    const words = Array.from({ length: 12 }, (_, i) => word(`w${i}`, i * 0.9, i * 0.9 + 0.85));
    const settings: CueSettings = { maxChars: 60, maxLines: 2, maxDuration: 2.5, minDuration: 0.5, hold: 0 };
    const cues = buildCues([seg(words)], settings);
    expect(cues.length).toBeGreaterThanOrEqual(4);
    for (const c of cues) {
      expect(c.end - c.start).toBeLessThanOrEqual(2.5 + 1e-9);
      expect(c.start).toBeGreaterThanOrEqual(0);
    }
    for (let i = 1; i < cues.length; i++) expect(cues[i].start).toBeGreaterThanOrEqual(cues[i - 1].end - 1e-9);
    // every word is preserved in order
    expect(cues.map((c) => c.text).join(' ')).toBe(words.map((w) => w.text).join(' '));
  });

  it('splits at pauses longer than 1.2 s', () => {
    const words = [word('یک', 0, 0.3), word('دو', 0.32, 0.6), word('سه', 2.0, 2.3), word('چهار', 2.32, 2.6)];
    const cues = buildCues([seg(words)], { ...base, hold: 0 });
    expect(cues.map((c) => c.text)).toEqual(['یک دو', 'سه چهار']);
    expect(cues[0].start).toBe(0);
    expect(cues[1].start).toBe(2.0);
  });

  it('splits after a sentence end once the cue is at least 24 characters long', () => {
    const first = ['امروز', 'هوا', 'بسیار', 'خوب', 'و', 'آفتابی', 'است.'];
    const second = ['فردا', 'باران', 'خواهد', 'بارید.'];
    const words = [...first, ...second].map((t, i) => word(t, i * 0.4, i * 0.4 + 0.35));
    const cues = buildCues([seg(words)], { ...base, hold: 0, maxChars: 60, maxLines: 2 });
    expect(cues.map((c) => c.text)).toEqual(['امروز هوا بسیار خوب و آفتابی است.', 'فردا باران خواهد بارید.']);
    // a short sentence is not split off on its own (avoids tiny flashing cues)
    const short = [word('بله.', 0, 0.3), word('حتماً', 0.35, 0.7), word('می‌آیم.', 0.75, 1.1)];
    const single = buildCues([seg(short)], { ...base, hold: 0, maxChars: 60, maxLines: 2 });
    expect(single.map((c) => c.text)).toEqual(['بله. حتماً می‌آیم.']);
  });

  it('keeps each non-wrapped cue line within maxChars', () => {
    const words = Array.from({ length: 20 }, (_, i) => word(['سلام', 'دنیای', 'زیبا', 'و', 'آرام'][i % 5] + (i % 4 === 3 ? '.' : ''), i * 0.3, i * 0.3 + 0.25));
    const settings: CueSettings = { maxChars: 18, maxLines: 2, maxDuration: 30, minDuration: 0.3, hold: 0 };
    const cues = buildCues([seg(words)], settings);
    expect(cues.length).toBeGreaterThan(1);
    for (const c of cues) {
      const lines = c.text.split('\n');
      expect(lines.length).toBeLessThanOrEqual(2);
      for (const l of lines) expect(l.length).toBeLessThanOrEqual(18);
    }
  });

  it('does not insert spaces for join-marked words (CJK / Khmer glue)', () => {
    const words = [word('ក', 0, 0.2), word('ម្', 0.2, 0.4, true), word('ព', 0.4, 0.6, true)];
    const cues = buildCues([seg(words)], { ...base, hold: 0 });
    expect(cues.map((c) => c.text)).toEqual(['កម្ព']);
  });

  it('creates a cue for a segment that has text but no word timings', () => {
    const textOnly: Segment = { ...seg([word('x', 2, 2.5)]), words: [], text: 'فقط متن' };
    const cues = buildCues([textOnly], { ...base, hold: 0 });
    expect(cues.length).toBe(1);
    expect(cues[0].text).toBe('فقط متن');
    expect(cues[0].start).toBe(2);
    expect(cues[0].end).toBeGreaterThanOrEqual(2.5);
  });

  it('enforces minimum duration and reading hold without overlapping the next cue', () => {
    const cues: Cue[] = [
      { id: 'a', start: 0, end: 0.1, text: 'A' },
      { id: 'b', start: 0.6, end: 0.7, text: 'B' },
      { id: 'c', start: 5, end: 5.05, text: 'C' },
    ];
    const out = normalizeCueTimings(cues, { minDuration: 0.8, maxDuration: 7, hold: 0.35 });
    expect(out[0].start).toBe(0);
    expect(out[0].end).toBeCloseTo(0.59, 5); // clamped just before the next cue (0.6 - 0.01)
    expect(out[1].end).toBeGreaterThanOrEqual(0.6 + 0.8); // min duration when the next cue is far
    expect(out[1].end).toBeCloseTo(1.4 + 0.35, 5); // min end + hold
    expect(out[2].end).toBeCloseTo(5.8 + 0.35, 5);
    for (let i = 1; i < out.length; i++) expect(out[i].start).toBeGreaterThanOrEqual(out[i - 1].end);
  });
});

describe('manual cue edits', () => {
  const cues: Cue[] = [
    { id: 'a', start: 0, end: 1, text: 'یک' },
    { id: 'b', start: 2, end: 3, text: 'دو' },
  ];

  it('customizeCues copies instead of aliasing', () => {
    const copy = customizeCues(cues);
    expect(copy).not.toBe(cues);
    expect(copy[0]).not.toBe(cues[0]);
    expect(copy).toEqual(cues);
  });

  it('editCue clamps start/end and guarantees a minimum cue length', () => {
    const out = editCue(cues, 'a', { text: 'تغییر', start: -4, end: -1 });
    expect(out[0]).toMatchObject({ id: 'a', start: 0, end: 0.05, text: 'تغییر' });
    expect(out[0].text).toBe('تغییر');
    expect(cues[0].text).toBe('یک'); // input untouched
    const out2 = editCue(cues, 'a', { start: 1.5, end: 1.52 });
    expect(out2[0].start).toBe(1.5);
    expect(out2[0].end).toBeCloseTo(1.55, 5);
    expect(editCue(cues, 'missing', { text: 'x' })).toEqual(cues);
  });

  it('insertCueAfter places a blank cue between neighbours and deleteCueAt removes by index', () => {
    const added = insertCueAfter(cues, 0);
    expect(added.length).toBe(3);
    expect(added[1].text).toBe('');
    expect(added[1].start).toBe(1);
    expect(added[1].end).toBeLessThanOrEqual(2 - 0.05);
    expect(added[1].end).toBeGreaterThan(added[1].start);
    const atEnd = insertCueAfter(cues, 1);
    expect(atEnd[2]).toMatchObject({ start: 3, text: '' });
    expect(atEnd[2].end).toBeCloseTo(5, 5);
    expect(deleteCueAt(cues, 0).map((c) => c.id)).toEqual(['b']);
    expect(deleteCueAt(cues, 5)).toEqual(cues);
  });

  it('shiftCues moves times by a global offset and clamps at zero', () => {
    expect(shiftCues(cues, 1.5).map((c) => [c.start, c.end])).toEqual([[1.5, 2.5], [3.5, 4.5]]);
    expect(shiftCues(cues, -5).map((c) => [c.start, c.end])).toEqual([[0, 0], [0, 0]]);
    const copy = shiftCues(cues, 0);
    expect(copy).not.toBe(cues);
    expect(copy[0]).not.toBe(cues[0]);
  });
});

describe('subtitle serializers', () => {
  const cues: Cue[] = [
    { id: '1', start: 0, end: 1.25, text: 'سلام' },
    { id: '2', start: 2, end: 3661.5, text: 'خط اول\nخط دوم' },
  ];

  it('formatSrt emits numbered cues with comma timestamps and a trailing blank line', () => {
    const srt = formatSrt(cues);
    expect(srt).toBe('1\n00:00:00,000 --> 00:00:01,250\nسلام\n\n2\n00:00:02,000 --> 01:01:01,500\nخط اول\nخط دوم\n');
    expect(formatSrt([])).toBe('');
  });

  it('formatVtt starts with WEBVTT and uses dot timestamps', () => {
    const vtt = formatVtt(cues);
    expect(vtt.startsWith('WEBVTT\n\n')).toBe(true);
    expect(vtt).toContain('00:00:00.000 --> 00:00:01.250\nسلام\n');
    expect(vtt).toContain('00:00:02.000 --> 01:01:01.500\nخط اول\nخط دوم\n');
    expect(formatVtt([])).toBe('WEBVTT\n\n');
  });

  it('formatVtt neutralizes "-->" inside cue text (would otherwise end the cue)', () => {
    const vtt = formatVtt([{ id: 'x', start: 0, end: 1, text: 'a --> b' }]);
    expect(vtt).toContain('a → b');
    expect(vtt.split('-->').length - 1).toBe(1);
  });

  it('formatSbv emits H:MM:SS.mmm,H:MM:SS.mmm lines with an unpadded hour', () => {
    expect(formatSbvTimestamp(0)).toBe('0:00:00.000');
    expect(formatSbvTimestamp(65.5)).toBe('0:01:05.500');
    expect(formatSbvTimestamp(3661.5)).toBe('1:01:01.500');
    expect(formatSbv(cues)).toBe('0:00:00.000,0:00:01.250\nسلام\n\n0:00:02.000,1:01:01.500\nخط اول\nخط دوم\n');
    expect(formatSbv([])).toBe('');
  });

  it('applies an offset in every serializer and clamps at zero', () => {
    expect(formatSrt(cues, 1)).toContain('00:00:01,000 --> 00:00:02,250');
    expect(formatVtt(cues, -1)).toContain('00:00:01.000 --> 01:01:00.500');
    expect(formatSbv([{ id: 'a', start: 0.5, end: 1, text: 'x' }], 1)).toBe('0:00:01.500,0:00:02.000\nx\n');
  });

  it('sanitizes CRLF and collapses excessive blank lines in cue text', () => {
    const srt = formatSrt([{ id: 'a', start: 0, end: 1, text: 'x\r\ny\r\n\r\n\r\n\r\nz  ' }]);
    expect(srt).toBe('1\n00:00:00,000 --> 00:00:01,000\nx\ny\n\nz\n');
  });
});

describe('cue defaults', () => {
  it('DEFAULT_CUE_SETTINGS is sane for Persian and English subtitles', () => {
    expect(DEFAULT_CUE_SETTINGS.maxLines).toBe(2);
    expect(DEFAULT_CUE_SETTINGS.maxChars).toBeGreaterThanOrEqual(32);
    expect(DEFAULT_CUE_SETTINGS.maxDuration).toBeGreaterThan(DEFAULT_CUE_SETTINGS.minDuration);
    expect(DEFAULT_CUE_SETTINGS.hold).toBeGreaterThan(0);
  });
});
