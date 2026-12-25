// Export engine: TXT, Markdown, JSON, CSV, SRT, WebVTT and SBV from a project, with options for edited vs original
// transcript, timestamps, speakers, Persian display normalization, Persian digits and subtitle offset.

import type { Cue, ExportFormat, ExportOptions, Project, Segment } from '../types';
import { applyTextStyle } from '../text/persian';
import { originalView, segmentsToPlainText, wordsText } from '../text/segment';
import { buildCues, formatSbv, formatSrt, formatVtt, shiftCues } from '../text/subtitles';
import { formatClock, formatTimestamp, sanitizeFileName } from '../util';

export const EXPORT_EXTENSIONS: Record<ExportFormat, string> = {
  txt: 'txt',
  md: 'md',
  json: 'json',
  csv: 'csv',
  srt: 'srt',
  vtt: 'vtt',
  sbv: 'sbv',
};

export const EXPORT_MIME: Record<ExportFormat, string> = {
  txt: 'text/plain;charset=utf-8',
  md: 'text/markdown;charset=utf-8',
  json: 'application/json;charset=utf-8',
  csv: 'text/csv;charset=utf-8',
  srt: 'application/x-subrip;charset=utf-8',
  vtt: 'text/vtt;charset=utf-8',
  sbv: 'text/plain;charset=utf-8',
};

const round3 = (n: number): number => Math.round(n * 1000) / 1000;

function styleText(text: string, opts: ExportOptions): string {
  return applyTextStyle(text, { normalizePersian: opts.normalizePersian, persianDigits: opts.persianDigits });
}

/** Segments used by an export (current or untouched original). */
export function exportSegments(project: Project, opts: Pick<ExportOptions, 'variant'>): Segment[] {
  return opts.variant === 'original' ? originalView(project.segments, project.originalSegments) : project.segments;
}

/** Cues used by an export: custom cues for the edited variant when present, otherwise generated from word timings. */
export function exportCues(project: Project, opts: Pick<ExportOptions, 'variant' | 'useEditedCues' | 'normalizePersian' | 'persianDigits'>): Cue[] {
  const variant = opts.variant;
  const segs = exportSegments(project, opts);
  const base =
    variant === 'edited' && opts.useEditedCues && project.cues && project.cues.length
      ? project.cues.map((c) => ({ ...c }))
      : buildCues(segs, project.cueSettings);
  return base.map((c) => ({ ...c, text: styleText(c.text, opts as ExportOptions) }));
}

export function buildTxt(project: Project, opts: ExportOptions): string {
  const segs = exportSegments(project, opts);
  const offset = opts.applyOffset ? project.offset : 0;
  const blocks: Array<{ seg: Segment; block: string }> = [];
  for (const seg of segs) {
    const text = styleText(seg.text, opts).trim();
    if (!text) continue;
    let head = '';
    if (opts.timestamps) head += `[${formatClock(Math.max(0, seg.start + offset), { hours: true })}] `;
    if (opts.speakers && seg.speaker) head += `${seg.speaker}: `;
    blocks.push({ seg, block: head + text });
  }
  let out = '';
  blocks.forEach(({ seg, block }, i) => {
    if (i > 0) out += seg.paraBreakBefore === false ? '\n' : '\n\n';
    out += block;
  });
  return out ? out + '\n' : '';
}

export function buildMarkdown(project: Project, opts: ExportOptions): string {
  const segs = exportSegments(project, opts);
  const offset = opts.applyOffset ? project.offset : 0;
  const lines: string[] = [];
  lines.push(`# ${project.name}`);
  lines.push('');
  const meta: string[] = [];
  if (project.language?.asr || project.language?.detected || project.language?.code) {
    meta.push(`Language: ${project.language.asr || project.language.detected || project.language.code}`);
  }
  meta.push(`Duration: ${formatClock(project.source.duration, { hours: true })}`);
  if (project.source.name) meta.push(`Source: ${project.source.name}`);
  lines.push(`> ${meta.join(' · ')}`);
  lines.push('');
  const groups: string[][] = [];
  let cur: string[] = [];
  for (const seg of segs) {
    const text = styleText(seg.text, opts).trim();
    if (!text) continue;
    if (cur.length && seg.paraBreakBefore !== false) {
      groups.push(cur);
      cur = [];
    }
    let line = '';
    if (opts.speakers && seg.speaker) line += `**${seg.speaker}** `;
    if (opts.timestamps) line += `\`${formatClock(Math.max(0, seg.start + offset), { hours: true })}\` `;
    line += text;
    cur.push(line);
  }
  if (cur.length) groups.push(cur);
  for (const g of groups) {
    lines.push(g.join('\n\n'));
    lines.push('');
  }
  return lines.join('\n').replace(/\n+$/, '\n');
}

export function buildJson(project: Project, opts: ExportOptions): string {
  const segs = exportSegments(project, opts);
  const offset = opts.applyOffset ? project.offset : 0;
  const cues = exportCues(project, opts);
  const styledOffset = shiftCues(cues, offset);
  const payload = {
    schema: 'goftar.export.v1',
    exportedAt: new Date().toISOString(),
    variant: opts.variant,
    project: {
      id: project.id,
      name: project.name,
      createdAt: new Date(project.createdAt).toISOString(),
      updatedAt: new Date(project.updatedAt).toISOString(),
      language: project.language,
      config: project.config,
      source: {
        kind: project.source.kind,
        name: project.source.name,
        mimeType: project.source.mimeType,
        size: project.source.size,
        duration: round3(project.source.duration),
        container: project.source.container ?? null,
      },
      refined: project.refined,
      offset: project.offset,
    },
    segments: segs.map((s, i) => ({
      index: i + 1,
      start: round3(s.start + offset),
      end: round3(s.end + offset),
      text: styleText(s.text, opts),
      ...(opts.variant === 'edited' ? { originalText: s.originalText, edited: s.edited, refined: Boolean(s.refined) } : {}),
      timing: s.timing,
      ...(opts.speakers && s.speaker ? { speaker: s.speaker } : {}),
      paragraphStart: s.paraBreakBefore !== false,
      ...(opts.includeWords ? { words: s.words.map((w) => ({ text: w.text, start: round3(w.start + offset), end: round3(w.end + offset), ...(w.join ? { join: true } : {}) })) } : {}),
    })),
    cues: styledOffset.map((c, i) => ({ index: i + 1, start: round3(c.start), end: round3(c.end), text: c.text })),
    text: segsToStyledText(segs, opts),
  };
  return JSON.stringify(payload, null, 2) + '\n';
}

function segsToStyledText(segs: Segment[], opts: ExportOptions): string {
  const styled = segs.map((s) => ({ ...s, text: styleText(s.text, opts) }));
  return segmentsToPlainText(styled, { paragraphs: true });
}

function csvCell(value: string | number | boolean): string {
  const s = String(value);
  if (/[",\n\r]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
  return s;
}

export function buildCsv(project: Project, opts: ExportOptions): string {
  const segs = exportSegments(project, opts);
  const offset = opts.applyOffset ? project.offset : 0;
  const header = ['index'];
  if (opts.timestamps) header.push('start', 'end', 'duration', 'start_seconds', 'end_seconds');
  header.push('text');
  if (opts.variant === 'edited') header.push('original_text', 'edited', 'refined');
  if (opts.speakers) header.push('speaker');
  if (opts.timestamps) header.push('paragraph_start');
  const rows: string[] = [header.join(',')];
  segs.forEach((seg, i) => {
    const start = Math.max(0, seg.start + offset);
    const end = Math.max(start, seg.end + offset);
    const row: Array<string | number | boolean> = [i + 1];
    if (opts.timestamps) row.push(formatTimestamp(start, '.'), formatTimestamp(end, '.'), round3(end - start), round3(start), round3(end));
    row.push(styleText(seg.text, opts));
    if (opts.variant === 'edited') row.push(seg.originalText, seg.edited, Boolean(seg.refined));
    if (opts.speakers) row.push(seg.speaker ?? '');
    if (opts.timestamps) row.push(seg.paraBreakBefore !== false);
    rows.push(row.map(csvCell).join(','));
  });
  return rows.join('\n') + '\n';
}

/** Render a project to the chosen export format. */
export function renderExport(project: Project, opts: ExportOptions): string {
  const offset = opts.applyOffset ? project.offset : 0;
  switch (opts.format) {
    case 'txt':
      return buildTxt(project, opts);
    case 'md':
      return buildMarkdown(project, opts);
    case 'json':
      return buildJson(project, opts);
    case 'csv':
      return buildCsv(project, opts);
    case 'srt': {
      const cues = exportCues(project, opts);
      const shifted = opts.applyOffset ? shiftCues(cues, project.offset) : cues;
      return formatSrt(shifted, 0);
    }
    case 'vtt': {
      const cues = exportCues(project, opts);
      const shifted = opts.applyOffset ? shiftCues(cues, project.offset) : cues;
      return formatVtt(shifted, 0);
    }
    case 'sbv': {
      const cues = exportCues(project, opts);
      const shifted = opts.applyOffset ? shiftCues(cues, project.offset) : cues;
      return formatSbv(shifted, 0);
    }
    default:
      void offset;
      return '';
  }
}

export interface ExportResult {
  fileName: string;
  mime: string;
  text: string;
  blob: Blob;
}

export function buildExport(project: Project, opts: ExportOptions): ExportResult {
  const text = renderExport(project, opts);
  const ext = EXPORT_EXTENSIONS[opts.format];
  const fileName = `${sanitizeFileName(opts.baseName || project.name || 'transcript')}.${ext}`;
  const mime = EXPORT_MIME[opts.format];
  return { fileName, mime, text, blob: new Blob([text], { type: mime }) };
}

/** Default base name for a project: source file name without extension. */
export function defaultBaseName(project: Project): string {
  const n = project.source.name || project.name || 'transcript';
  const dot = n.lastIndexOf('.');
  return sanitizeFileName((dot > 0 ? n.slice(0, dot) : n) || 'transcript');
}

/** Text used for previews/snippets in the Projects list. */
export function projectSnippet(project: Project): string {
  const first = project.segments.find((s) => s.text.trim());
  return (first?.text ?? '').replace(/\s+/g, ' ').slice(0, 140);
}

/** Words of a segment as plain text (used by tests). */
export const segmentWordsText = (seg: Segment): string => wordsText(seg.words);
