// Unit tests: word stream → segments, editing, second-pass refinement that preserves user edits, and helpers.

import { describe, expect, it } from 'vitest';
import type { AsrWord } from '../../src/lib/engine/protocol';
import type { Segment, Word } from '../../src/lib/types';
import {
  cleanWords,
  countWords,
  originalView,
  redistributeWords,
  refineSegments,
  revertSegment,
  segmentsFromWords,
  segmentsToPlainText,
  updateSegmentText,
  wordsText,
} from '../../src/lib/text/segment';

const w = (text: string, start: number, end: number, join = false): AsrWord => (join ? { text, start, end, join: true } : { text, start, end });

describe('wordsText', () => {
  it('joins words with spaces unless join is set and skips formatting tokens', () => {
    expect(wordsText([w('سلام', 0, 1), w('دنیا', 1, 2), w('\n', 2, 2), w('!', 2, 2.1, true)])).toBe('سلام دنیا!');
    expect(wordsText([w('ក', 0, 1), w('ម្', 1, 2, true), w('ព', 2, 3, true)])).toBe('កម្ព');
    expect(wordsText([])).toBe('');
  });
});

describe('cleanWords', () => {
  it('drops empty/formatting tokens and clamps negative or inverted times', () => {
    expect(cleanWords([w('\n\n', 0, 0), w('', 0, 1), w('a', -1, -2), w('b', 2, 1), w('c', 3, 4, true)])).toEqual([
      { text: 'a', start: 0, end: 0 },
      { text: 'b', start: 2, end: 2 },
      { text: 'c', start: 3, end: 4, join: true },
    ]);
  });
});

describe('segmentsFromWords', () => {
  it('starts a new segment at line and paragraph breaks and tracks paragraph starts', () => {
    const segs = segmentsFromWords([
      w('پاراگراف', 0, 0.5),
      w('اول', 0.5, 1),
      w('\n', 1, 1),
      w('خط', 1, 1.2),
      w('دوم', 1.2, 1.5),
      w('\n\n', 1.5, 1.5),
      w('پاراگراف', 1.6, 2),
      w('دوم', 2, 2.5),
    ]);
    expect(segs.map((s) => s.text)).toEqual(['پاراگراف اول', 'خط دوم', 'پاراگراف دوم']);
    expect(segs.map((s) => s.paraBreakBefore)).toEqual([true, false, true]);
    expect(segs.map((s) => [s.start, s.end])).toEqual([[0, 1], [1, 1.5], [1.6, 2.5]]);
    expect(segs.every((s) => s.timing === 'exact' && !s.edited && s.originalText === s.text)).toBe(true);
    expect(new Set(segs.map((s) => s.id)).size).toBe(3);
  });

  it('forces the first segment to start a paragraph even if the stream begins with a single break', () => {
    const segs = segmentsFromWords([w('\n', 0, 0), w('سلام', 0, 0.5)]);
    expect(segs.length).toBe(1);
    expect(segs[0].paraBreakBefore).toBe(true);
  });

  it('splits on long pauses (> 2.5 s) when no formatting tokens are present', () => {
    const segs = segmentsFromWords([w('اول', 0, 0.5), w('دوم', 0.6, 1.0), w('سوم', 4.0, 4.5), w('چهارم', 4.6, 5.0)]);
    expect(segs.map((s) => s.text)).toEqual(['اول دوم', 'سوم چهارم']);
    expect(segs[0].paraBreakBefore).toBe(true);
    expect(segs[1].paraBreakBefore).toBe(false);
  });

  it('returns an empty list when there are no real words', () => {
    expect(segmentsFromWords([])).toEqual([]);
    expect(segmentsFromWords([w('\n', 0, 0), w('\n\n', 0, 0)])).toEqual([]);
  });
});

describe('editing segments', () => {
  const seg = segmentsFromWords([w('سلام', 0, 0.5), w('دنیا', 0.5, 1)])[0];

  it('updateSegmentText normalizes whitespace, marks edited/approx and redistributes word timings', () => {
    const edited = updateSegmentText(seg, '  سلام   دنیای   زیبا  ');
    expect(edited.text).toBe('سلام دنیای زیبا');
    expect(edited.edited).toBe(true);
    expect(edited.timing).toBe('approx');
    expect(edited.originalText).toBe('سلام دنیا');
    expect(edited.words.map((x) => x.text)).toEqual(['سلام', 'دنیای', 'زیبا']);
    expect(edited.words[0].start).toBe(0);
    expect(edited.words[2].end).toBeCloseTo(1, 6);
    for (let i = 1; i < edited.words.length; i++) expect(edited.words[i].start).toBeCloseTo(edited.words[i - 1].end, 6);
  });

  it('reverting to the original text clears the edited flag', () => {
    const edited = updateSegmentText(seg, 'متن تازه');
    const same = updateSegmentText(edited, 'سلام دنیا');
    expect(same.edited).toBe(false);
    expect(same.timing).toBe('exact');
    const reverted = revertSegment(edited);
    expect(reverted).toMatchObject({ text: 'سلام دنیا', edited: false, refined: false, start: 0, end: 1, timing: 'exact' });
    expect(reverted.words.length).toBe(2);
  });

  it('redistributeWords splits the duration proportionally to token length', () => {
    const words = redistributeWords('aa bbbb', 10, 13);
    expect(words.map((x) => x.text)).toEqual(['aa', 'bbbb']);
    expect(words[0].start).toBe(10);
    expect(words[0].end).toBeCloseTo(11, 6);
    expect(words[1].start).toBeCloseTo(11, 6);
    expect(words[1].end).toBeCloseTo(13, 6);
    expect(redistributeWords('   ', 0, 5)).toEqual([]);
  });
});

describe('second-pass refinement (never overwrites user edits)', () => {
  const existing: Segment[] = [
    { ...segmentsFromWords([w('سلام', 0, 1), w('دنیا', 1, 2)])[0], id: 'a' },
    { ...segmentsFromWords([w('این', 2, 3), w('یک', 3, 4), w('آزمایش', 4, 5)])[0], id: 'b' },
    { ...segmentsFromWords([w('پایان', 5, 7)])[0], id: 'c' },
  ];
  // user edits segment b
  existing[1] = updateSegmentText(existing[1], 'این یک آزمون است');
  const refined: Segment[] = segmentsFromWords([
    w('سلام', 0, 0.9),
    w('دنیا!', 0.95, 1.9),
    w('این', 2, 3),
    w('یک', 3, 4),
    w('آزمایش', 4, 5),
    w('پایان', 5.1, 6.9),
  ]);

  it('keeps edited segments byte-for-byte and replaces unedited ones with refined words', () => {
    const { segments, changed } = refineSegments(existing, refined);
    expect(segments[0].text).toBe('سلام دنیا!');
    expect(segments[0].refined).toBe(true);
    expect(segments[1]).toBe(existing[1]); // same object: untouched edited segment
    expect(segments[1].text).toBe('این یک آزمون است');
    expect(segments[1].edited).toBe(true);
    expect(segments[2].text).toBe('پایان');
    expect(segments[2].refined).toBeUndefined();
    expect(changed).toBe(1);
  });

  it('assigns every refined word to exactly one segment by midpoint and drops nothing', () => {
    const { segments } = refineSegments(existing, refined);
    const allText = segments.map((s) => s.text).join(' ');
    expect(allText).toContain('دنیا!');
    expect(segments[2].words.map((x) => x.text)).toEqual(['پایان']);
    expect(segments[2].words[0].start).toBeCloseTo(5.1, 6);
  });

  it('returns the original array when refinement produces no words or input is empty', () => {
    expect(refineSegments([], refined).segments).toEqual([]);
    expect(refineSegments(existing, []).segments).toBe(existing);
    expect(refineSegments(existing, [segmentsFromWords([])[0]].filter(Boolean) as Segment[]).segments).toBe(existing);
  });

  it('words outside the existing time range are clamped to the nearest segment', () => {
    const only: Segment[] = [{ ...segmentsFromWords([w('یک', 1, 2)])[0], id: 'x' }];
    const late: Segment[] = segmentsFromWords([w('دو', 10, 11)]);
    const { segments } = refineSegments(only, late);
    expect(segments[0].text).toBe('دو');
  });
});

describe('plain text, counts and original view', () => {
  const segs = segmentsFromWords([w('اول', 0, 1), w('\n', 1, 1), w('خط', 1, 2), w('\n\n', 2, 2), w('دوم', 2, 3)]);

  it('segmentsToPlainText uses blank lines between paragraphs and single newlines for line breaks', () => {
    expect(segmentsToPlainText(segs)).toBe('اول\nخط\n\nدوم');
    expect(segmentsToPlainText(segs, { paragraphs: false })).toBe('اول\nخط\nدوم');
    expect(segmentsToPlainText([])).toBe('');
  });

  it('countWords ignores formatting tokens', () => {
    expect(countWords(segs)).toBe(3);
    expect(countWords([])).toBe(0);
  });

  it('originalView prefers the stored original segments and otherwise reconstructs from originalText', () => {
    expect(originalView(segs, segs.map((s) => ({ ...s, text: 'اصلی', originalText: 'اصلی' }))).map((s) => s.text)).toEqual(['اصلی', 'اصلی', 'اصلی']);
    const edited = segs.map((s) => updateSegmentText(s, 'ویرایش'));
    const orig = originalView(edited, []);
    expect(orig.map((s) => s.text)).toEqual(['اول', 'خط', 'دوم']);
    expect(orig.every((s) => !s.edited)).toBe(true);
  });
});

describe('Word helper', () => {
  it('distinguishes join-marked words', () => {
    const a: Word = { text: 'x', start: 0, end: 1 };
    const b: Word = { text: 'y', start: 1, end: 2, join: true };
    expect(wordsText([a, b])).toBe('xy');
  });
});
