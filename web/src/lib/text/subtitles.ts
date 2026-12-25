// Subtitle cue generation from transcript segments (word-timed, with sentence/pause/length/duration limits) and
// SRT / WebVTT / SBV serializers. All timings are deterministic pure functions of the segments and settings.

import type { Cue, CueSettings, Segment, Word } from '../types';
import { formatTimestamp, uid } from '../util';
import { cleanWords, wordsText } from './segment';

const SENTENCE_END = /[.!?…؟।۔]["'»”’)\]]*$/;

/** Wrap cue text into at most `maxLines` lines of up to `maxChars` characters, preferring word boundaries. */
export function wrapCueLines(text: string, maxChars: number, maxLines: number): string {
  const clean = text.replace(/\s+/g, ' ').trim();
  if (!clean) return '';
  const words = clean.split(' ');
  if (clean.length <= maxChars || maxLines <= 1) return clean;
  const lines: string[] = [];
  let cur = '';
  for (const w of words) {
    if (!cur) cur = w;
    else if (cur.length + 1 + w.length <= maxChars) cur += ' ' + w;
    else {
      lines.push(cur);
      cur = w;
    }
  }
  if (cur) lines.push(cur);
  if (lines.length <= maxLines) return lines.join('\n');
  // A single unbreakable chunk (or very long words): balance words across the allowed lines.
  const perLine = Math.ceil(words.length / maxLines);
  const balanced: string[] = [];
  for (let i = 0; i < words.length; i += perLine) balanced.push(words.slice(i, i + perLine).join(' '));
  return balanced.slice(0, maxLines).join('\n');
}

/**
 * Pure cue-list edits used by the subtitle editor (exported for unit tests). Callers first "customize" the list
 * (materialise auto-generated cues) so manual work is never discarded when a setting or segment changes.
 */
export function customizeCues(cues: Cue[]): Cue[] {
  return cues.map((c) => ({ ...c }));
}

/** Edit a cue's text and/or times. Times are clamped so start ≥ 0 and end ≥ start + 0.05. */
export function editCue(cues: Cue[], id: string, patch: Partial<Pick<Cue, 'text' | 'start' | 'end'>>): Cue[] {
  return cues.map((c) => {
    if (c.id !== id) return c;
    const start = patch.start !== undefined && Number.isFinite(patch.start) ? Math.max(0, patch.start) : c.start;
    let end = patch.end !== undefined && Number.isFinite(patch.end) ? Math.max(0, patch.end) : c.end;
    if (end < start + 0.05) end = start + 0.05;
    return { ...c, start, end, text: patch.text !== undefined ? patch.text : c.text };
  });
}

/** Insert a blank 2-second cue after `index` (or at the end when index is the last cue). */
export function insertCueAfter(cues: Cue[], index: number): Cue[] {
  const prev = cues[index];
  const next = cues[index + 1];
  const start = prev ? prev.end : 0;
  const maxEnd = next ? next.start - 0.05 : start + 2;
  const end = Math.max(start + 0.2, Math.min(start + 2, maxEnd));
  const cue: Cue = { id: uid('cue'), start, end, text: '' };
  const out = cues.slice();
  out.splice(index + 1, 0, cue);
  return out;
}

/** Delete the cue at `index`. */
export function deleteCueAt(cues: Cue[], index: number): Cue[] {
  return cues.filter((_, i) => i !== index);
}

export function makeCue(words: Word[], settings: CueSettings): Cue {
  const ws = cleanWords(words);
  const start = ws.length ? ws[0].start : 0;
  const end = ws.length ? Math.max(start + 0.01, ws[ws.length - 1].end) : start + 0.01;
  const maxChars = Math.max(10, settings.maxChars);
  const maxLines = Math.max(1, Math.min(3, settings.maxLines));
  return { id: uid('cue'), start, end, text: wrapCueLines(wordsText(ws), maxChars, maxLines) };
}

/** Generate subtitle cues from segments using word timings. */
export function buildCues(segments: Segment[], settings: CueSettings): Cue[] {
  const maxChars = Math.max(10, settings.maxChars);
  const maxLines = Math.max(1, Math.min(3, settings.maxLines));
  const maxLen = maxChars * maxLines;
  const maxDuration = Math.max(1, settings.maxDuration);
  const raw: Cue[] = [];

  for (const seg of segments) {
    const words = cleanWords(seg.words);
    if (!words.length) {
      if (seg.text.trim()) {
        raw.push({
          id: uid('cue'),
          start: seg.start,
          end: Math.max(seg.end, seg.start + 0.5),
          text: wrapCueLines(seg.text, maxChars, maxLines),
        });
      }
      continue;
    }
    let cur: Word[] = [];
    let curLen = 0;
    const flush = () => {
      if (!cur.length) return;
      raw.push(makeCue(cur, settings));
      cur = [];
      curLen = 0;
    };
    for (const w of words) {
      const joiner = cur.length === 0 ? 0 : w.join ? 0 : 1;
      const addLen = joiner + w.text.length;
      const start = cur.length ? cur[0].start : w.start;
      const prev = cur[cur.length - 1];
      const exceedsLen = cur.length > 0 && curLen + addLen > maxLen;
      const exceedsDur = cur.length > 0 && w.end - start > maxDuration;
      const pauseBreak = !!prev && w.start - prev.end > 1.2;
      const sentenceBreak = !!prev && SENTENCE_END.test(prev.text) && curLen >= Math.min(24, maxLen * 0.3);
      if (cur.length && (exceedsLen || exceedsDur || pauseBreak || sentenceBreak)) flush();
      cur.push(w);
      curLen += (cur.length === 1 ? 0 : w.join ? 0 : 1) + w.text.length;
    }
    flush();
  }
  return normalizeCueTimings(raw, settings);
}

/** Enforce minimum durations, reading hold time, and non-overlapping cues. */
export function normalizeCueTimings(cues: Cue[], settings: Pick<CueSettings, 'minDuration' | 'maxDuration' | 'hold'>): Cue[] {
  const minDur = Math.max(0.2, settings.minDuration);
  const hold = Math.max(0, settings.hold);
  const out: Cue[] = [];
  for (let i = 0; i < cues.length; i++) {
    const c = cues[i];
    const start = Math.max(0, c.start);
    const next = cues[i + 1];
    const nextStart = next ? Math.max(0, next.start) : Infinity;
    let end = Math.max(c.end, start + 0.05);
    if (nextStart !== Infinity && end > nextStart - 0.01) {
      end = Math.max(start + 0.02, nextStart - 0.01);
    }
    const minEnd = start + minDur;
    if (end < minEnd) end = nextStart !== Infinity ? Math.max(end, Math.min(minEnd, nextStart - 0.01)) : minEnd;
    const holdEnd = end + hold;
    const held = Math.min(holdEnd, nextStart === Infinity ? holdEnd : Math.max(end, nextStart - 0.04));
    if (held > end) end = held;
    out.push({ ...c, start, end });
  }
  return out;
}

/** Shift cues by a global offset (seconds); times are clamped at 0. */
export function shiftCues(cues: Cue[], offset: number): Cue[] {
  if (!offset) return cues.map((c) => ({ ...c }));
  return cues.map((c) => ({
    ...c,
    start: Math.max(0, c.start + offset),
    end: Math.max(0, c.end + offset),
  }));
}

function sanitizeCueText(text: string): string {
  return text.replace(/\r\n?/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
}

/** SubRip (.srt) */
export function formatSrt(cues: Cue[], offset = 0): string {
  const shifted = shiftCues(cues, offset);
  return (
    shifted
      .map((c, i) => `${i + 1}\n${formatTimestamp(c.start, ',')} --> ${formatTimestamp(c.end, ',')}\n${sanitizeCueText(c.text)}\n`)
      .join('\n') || ''
  );
}

/** WebVTT (.vtt) */
export function formatVtt(cues: Cue[], offset = 0): string {
  const shifted = shiftCues(cues, offset);
  const body = shifted
    .map((c) => `${formatTimestamp(c.start, '.')} --> ${formatTimestamp(c.end, '.')}\n${sanitizeCueText(c.text).replace(/-->/g, '→')}\n`)
    .join('\n');
  return `WEBVTT\n\n${body}`;
}

/** YouTube SBV (.sbv): `H:MM:SS.mmm,H:MM:SS.mmm` with an unpadded hour. */
export function formatSbvTimestamp(seconds: number): string {
  const ts = formatTimestamp(seconds, '.');
  return ts.startsWith('0') ? ts.slice(1) : ts;
}

export function formatSbv(cues: Cue[], offset = 0): string {
  const shifted = shiftCues(cues, offset);
  return (
    shifted
      .map((c) => `${formatSbvTimestamp(c.start)},${formatSbvTimestamp(c.end)}\n${sanitizeCueText(c.text)}\n`)
      .join('\n') || ''
  );
}
