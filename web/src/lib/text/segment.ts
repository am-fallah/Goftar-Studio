// Transcript structure: word lists → paragraph/line segments, editing, and second-pass refinement that never
// overwrites user-edited segments.

import type { AsrWord } from '../engine/protocol';
import type { Segment, Word } from '../types';
import { uid } from '../util';

export const isBreakToken = (w: { text: string }): boolean => w.text === '\n' || w.text === '\n\n';

/** Join words the way TinyASR marks them: `join: true` means no space before the word. */
export function wordsText(words: Array<Pick<Word, 'text' | 'join'>>): string {
  let out = '';
  let first = true;
  for (const w of words) {
    const t = w.text;
    if (!t || isBreakToken(w)) continue;
    if (first) {
      out = t;
      first = false;
    } else {
      out += w.join ? t : ' ' + t;
    }
  }
  return out;
}

export function cleanWords(words: Word[]): Word[] {
  const out: Word[] = [];
  for (const w of words) {
    if (!w.text || isBreakToken(w)) continue;
    const start = Math.max(0, w.start);
    const cw: Word = { text: w.text, start, end: Math.max(start, w.end) };
    if (w.join) cw.join = true;
    out.push(cw);
  }
  return out;
}

function makeSegment(words: Word[], paraBreakBefore: boolean): Segment | null {
  const ws = cleanWords(words);
  if (!ws.length) return null;
  const start = ws[0].start;
  const end = Math.max(start, ws[ws.length - 1].end);
  const text = wordsText(ws);
  return {
    id: uid('seg'),
    start,
    end,
    text,
    words: ws,
    edited: false,
    originalText: text,
    originalStart: start,
    originalEnd: end,
    timing: 'exact',
    paraBreakBefore,
  };
}

/**
 * Build segments from TinyASR's word stream. "\n\n" starts a new paragraph (paraBreakBefore = true), "\n" a new line
 * within the paragraph. When the stream contains no formatting tokens at all (e.g. the optional paragraph model was
 * unavailable), long pauses (> 2.5 s) split segments so long transcripts stay editable.
 */
export function segmentsFromWords(input: AsrWord[]): Segment[] {
  const words = input as Word[];
  const hasBreaks = words.some(isBreakToken);
  const out: Segment[] = [];
  let cur: Word[] = [];
  let nextPara = true;

  const flush = (para: boolean) => {
    const seg = makeSegment(cur, nextPara);
    if (seg) {
      out.push(seg);
      nextPara = para;
    }
    cur = [];
  };

  if (hasBreaks) {
    for (const w of words) {
      if (w.text === '\n\n') flush(true);
      else if (w.text === '\n') flush(false);
      else cur.push(w);
    }
    flush(false);
  } else {
    let prevEnd: number | null = null;
    for (const w of words) {
      if (prevEnd !== null && w.start - prevEnd > 2.5 && cur.length) flush(false);
      cur.push(w);
      prevEnd = Math.max(prevEnd ?? 0, w.end);
    }
    flush(false);
  }
  // The very first paragraph marker is always true for a clean document.
  if (out.length) out[0].paraBreakBefore = true;
  return out;
}

/** Distribute timing across whitespace-separated tokens in proportion to their length (for edited text). */
export function redistributeWords(text: string, start: number, end: number): Word[] {
  const tokens = text.trim().split(/\s+/).filter(Boolean);
  if (!tokens.length) return [];
  const weights = tokens.map((t) => Math.max(1, [...t].length));
  const total = weights.reduce((a, b) => a + b, 0);
  const dur = Math.max(0, end - start);
  const words: Word[] = [];
  let acc = 0;
  for (let i = 0; i < tokens.length; i++) {
    const wStart = start + (dur * acc) / total;
    acc += weights[i];
    const wEnd = start + (dur * acc) / total;
    words.push({ text: tokens[i], start: wStart, end: wEnd });
  }
  return words;
}

/** Replace a segment's text from the editor. Marked edited so refinement/re-transcription never overwrite it. */
export function updateSegmentText(seg: Segment, newText: string): Segment {
  const text = newText.replace(/\r\n/g, '\n').replace(/[ \t]+/g, ' ').trim();
  const edited = text !== seg.originalText;
  const words = redistributeWords(text, seg.start, Math.max(seg.end, seg.start + 0.2));
  return {
    ...seg,
    text,
    words,
    edited,
    timing: edited ? 'approx' : 'exact',
  };
}

/** Discard a user edit and restore the first ASR output for that segment. */
export function revertSegment(seg: Segment): Segment {
  const words = redistributeWords(seg.originalText, seg.originalStart, Math.max(seg.originalEnd, seg.originalStart + 0.2));
  return {
    ...seg,
    text: seg.originalText,
    words,
    start: seg.originalStart,
    end: seg.originalEnd,
    edited: false,
    refined: false,
    timing: 'exact',
  };
}

/**
 * Second-pass refinement: re-decode the whole recording with a wider beam and merge the result into segments.
 *  - Edited segments are kept byte-for-byte (never overwritten).
 *  - Every refined word is assigned to the segment whose time range contains its midpoint, so each word lands in
 *    exactly one segment and boundaries stay aligned with the existing structure.
 *  - A non-edited segment with no refined words in its range keeps its original text.
 */
export function refineSegments(existing: Segment[], refined: Segment[]): { segments: Segment[]; changed: number } {
  if (!existing.length || !refined.length) return { segments: existing, changed: 0 };
  const refinedWords = refined.flatMap((s) => cleanWords(s.words));
  if (!refinedWords.length) return { segments: existing, changed: 0 };
  const buckets: Word[][] = existing.map(() => []);
  const firstStart = existing[0].start;
  const lastEnd = existing[existing.length - 1].end;
  for (const w of refinedWords) {
    const mid = (w.start + w.end) / 2;
    let idx = existing.findIndex((s) => mid >= s.start && mid < s.end);
    if (idx < 0) idx = mid < firstStart ? 0 : mid >= lastEnd ? existing.length - 1 : 0;
    buckets[idx].push(w);
  }
  let changed = 0;
  const segments = existing.map((seg, i) => {
    if (seg.edited) return seg;
    const ws = buckets[i];
    if (!ws.length) return seg;
    const text = wordsText(ws);
    if (!text.trim()) return seg;
    const changedHere = text !== seg.text;
    if (changedHere) changed++;
    return {
      ...seg,
      text,
      words: ws,
      refined: changedHere ? true : seg.refined,
      timing: 'exact' as const,
    };
  });
  return { segments, changed };
}

/** Build a plain-text transcript from segments (blank line between paragraphs, single newline for line breaks). */
export function segmentsToPlainText(segments: Segment[], opts: { paragraphs?: boolean } = {}): string {
  const paragraphs = opts.paragraphs !== false;
  let out = '';
  segments.forEach((seg, i) => {
    if (!seg.text.trim()) return;
    if (i > 0 || out) out += paragraphs && seg.paraBreakBefore !== false ? '\n\n' : '\n';
    out += seg.text;
  });
  return out;
}

/** Total word count across segments. */
export function countWords(segments: Segment[]): number {
  let n = 0;
  for (const s of segments) n += s.words.filter((w) => !isBreakToken(w)).length;
  return n;
}

/** Original (unedited, pre-refinement) view of segments for exports. */
export function originalView(segments: Segment[], originalSegments: Segment[]): Segment[] {
  if (originalSegments.length) return originalSegments;
  return segments.map((s) => ({
    ...s,
    text: s.originalText,
    start: s.originalStart,
    end: s.originalEnd,
    words: redistributeWords(s.originalText, s.originalStart, Math.max(s.originalEnd, s.originalStart + 0.2)),
    edited: false,
  }));
}
