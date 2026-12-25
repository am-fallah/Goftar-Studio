// Unit tests: the export engine for TXT, Markdown, JSON, CSV, SRT, WebVTT and SBV with every option combination.

import { describe, expect, it } from 'vitest';
import { DEFAULT_CUE_SETTINGS, DEFAULT_EXPORT_OPTIONS, type ExportOptions, type Project, type Segment, type Word } from '../../src/lib/types';
import { buildExport, buildCsv, buildJson, buildMarkdown, buildTxt, defaultBaseName, exportCues, exportSegments, projectSnippet, renderExport } from '../../src/lib/export/exporters';
import { segmentsFromWords, updateSegmentText } from '../../src/lib/text/segment';

const mkWords = (pairs: Array<[string, number, number]>): Word[] => pairs.map(([text, start, end]) => ({ text, start, end }));

function segOf(pairs: Array<[string, number, number]>, extra: Partial<Segment> = {}): Segment {
  const s = segmentsFromWords(mkWords(pairs))[0];
  return { ...s, ...extra };
}

function makeProject(): Project {
  // seg1 has an Arabic Yeh/Kaf and a user edit; seg2 is refined (unedited); seg3 has a digit and a comma.
  const original1 = segOf([['سلام', 0, 0.5], ['كتاب', 0.5, 1.0]]);
  const edited1 = updateSegmentText(original1, 'سلام کتاب من');
  edited1.speaker = 'S1';
  edited1.paraBreakBefore = true;
  const seg2 = segOf([['دنیا', 2.0, 2.4], ['است.', 2.4, 2.8]], { refined: true, paraBreakBefore: false });
  seg2.speaker = 'S2';
  const seg3 = segOf([['پایان', 5.0, 5.4], ['3', 5.4, 5.7]]);
  seg3.paraBreakBefore = true;
  seg3.text = 'پایان 3';
  seg3.speaker = 'S1';
  const originalSegments: Segment[] = [
    { ...original1, id: 'o1' },
    segOf([['دنیا', 2.0, 2.4], ['نیست.', 2.4, 2.8]], { id: 'o2', paraBreakBefore: false }),
    { ...seg3, id: 'o3', text: 'پایان 3' },
  ];
  return {
    schema: 1,
    id: 'prj_test',
    name: 'جلسهٔ هفتگی / Q&A',
    createdAt: 0,
    updatedAt: 0,
    status: 'ready',
    source: { kind: 'audio', name: 'sample clip.mp3', mimeType: 'audio/mpeg', size: 12345, duration: 6, persisted: true, mediaKey: 'k' },
    language: { mode: 'auto', code: 'fa', detected: 'fa', confidence: 0.93, asr: 'fa' },
    config: { modelId: 'fa', quality: 'balanced', hints: '' },
    segments: [edited1, seg2, seg3],
    originalSegments,
    transcribed: true,
    refined: true,
    cues: [
      { id: 'c1', start: 0, end: 1.0, text: 'سلام كتاب من' },
      { id: 'c2', start: 2.0, end: 2.8, text: 'دنیا است.' },
    ],
    cueSettings: { ...DEFAULT_CUE_SETTINGS, maxChars: 42, maxLines: 2 },
    offset: 1,
    stats: { words: 7, duration: 6 },
  };
}

const opts = (format: ExportOptions['format'], patch: Partial<ExportOptions> = {}): ExportOptions => ({
  ...DEFAULT_EXPORT_OPTIONS,
  format,
  baseName: '',
  ...patch,
});

describe('exportSegments / exportCues', () => {
  const p = makeProject();

  it('picks edited or original segments', () => {
    expect(exportSegments(p, { variant: 'edited' }).map((s) => s.text)).toEqual(['سلام کتاب من', 'دنیا است.', 'پایان 3']);
    expect(exportSegments(p, { variant: 'original' }).map((s) => s.text)).toEqual(['سلام كتاب', 'دنیا نیست.', 'پایان 3']);
  });

  it('uses custom cues only for the edited variant when useEditedCues is on', () => {
    expect(exportCues(p, { variant: 'edited', useEditedCues: true, normalizePersian: false, persianDigits: false }).map((c) => c.text)).toEqual(['سلام كتاب من', 'دنیا است.']);
    const auto = exportCues(p, { variant: 'edited', useEditedCues: false, normalizePersian: false, persianDigits: false });
    expect(auto.length).toBeGreaterThanOrEqual(3);
    expect(auto.map((c) => c.text).join(' ')).toContain('سلام کتاب من');
    const original = exportCues(p, { variant: 'original', useEditedCues: true, normalizePersian: false, persianDigits: false });
    expect(original.map((c) => c.text).join(' ')).toContain('كتاب');
    expect(original.map((c) => c.text).join(' ')).not.toContain('کتاب');
  });

  it('applies Persian normalization and Persian digits to cues', () => {
    const cues = exportCues(p, { variant: 'edited', useEditedCues: true, normalizePersian: true, persianDigits: true });
    expect(cues[0].text).toBe('سلام کتاب من');
    const auto = exportCues(p, { variant: 'edited', useEditedCues: false, normalizePersian: true, persianDigits: true });
    expect(auto[auto.length - 1].text).toContain('۳');
  });
});

describe('TXT export', () => {
  const p = makeProject();

  it('formats paragraphs, timestamps (with offset) and speaker labels', () => {
    const txt = buildTxt(p, opts('txt'));
    // seg1 (start 0 + offset 1 = 1 s), seg2 on the same paragraph (single newline), seg3 new paragraph (blank line)
    expect(txt).toBe('[0:00:01] S1: سلام کتاب من\n[0:00:03] S2: دنیا است.\n\n[0:00:06] S1: پایان 3\n');
  });

  it('omits timestamps/speakers and offset when disabled, and can export the original variant', () => {
    const plain = buildTxt(p, opts('txt', { timestamps: false, speakers: false, applyOffset: false }));
    expect(plain).toBe('سلام کتاب من\nدنیا است.\n\nپایان 3\n');
    const orig = buildTxt(p, opts('txt', { variant: 'original', timestamps: false, speakers: false }));
    expect(orig).toBe('سلام كتاب\nدنیا نیست.\n\nپایان 3\n');
  });

  it('applies display normalization and Persian digits non-destructively', () => {
    const out = buildTxt(p, opts('txt', { variant: 'original', timestamps: false, speakers: false, normalizePersian: true, persianDigits: true }));
    expect(out).toBe('سلام کتاب\nدنیا نیست.\n\nپایان ۳\n');
    // source project is untouched
    expect(p.segments[0].text).toBe('سلام کتاب من');
    expect(p.originalSegments[0].text).toBe('سلام كتاب');
  });

  it('returns an empty string for a project without text', () => {
    const empty = { ...p, segments: [], originalSegments: [] };
    expect(buildTxt(empty, opts('txt'))).toBe('');
  });
});

describe('Markdown export', () => {
  const p = makeProject();

  it('renders a title, metadata blockquote, speaker labels and timestamps', () => {
    const md = buildMarkdown(p, opts('md'));
    expect(md.startsWith('# جلسهٔ هفتگی / Q&A\n\n')).toBe(true);
    expect(md).toContain('> Language: fa · Duration: 0:00:06 · Source: sample clip.mp3');
    expect(md).toContain('**S1** `0:00:01` سلام کتاب من');
    expect(md).toContain('**S2** `0:00:03` دنیا است.');
    expect(md).toContain('**S1** `0:00:06` پایان 3');
    expect(md).not.toContain('\n\n\n');
  });

  it('keeps the original variant and normalization consistent', () => {
    const md = buildMarkdown(p, opts('md', { variant: 'original', timestamps: false, speakers: false, normalizePersian: true }));
    expect(md).toContain('سلام کتاب\n\nدنیا نیست.\n\nپایان 3');
    expect(md).not.toContain('**');
  });
});

describe('JSON export', () => {
  const p = makeProject();

  it('emits a versioned, parseable document with segments, cues, text and metadata', () => {
    const doc = JSON.parse(buildJson(p, opts('json')));
    expect(doc.schema).toBe('goftar.export.v1');
    expect(doc.variant).toBe('edited');
    expect(typeof doc.exportedAt).toBe('string');
    expect(doc.project).toMatchObject({ id: 'prj_test', name: 'جلسهٔ هفتگی / Q&A', refined: true, offset: 1 });
    expect(doc.project.language).toMatchObject({ code: 'fa', detected: 'fa', confidence: 0.93 });
    expect(doc.project.source).toMatchObject({ kind: 'audio', name: 'sample clip.mp3', duration: 6, container: null });
    expect(doc.segments).toHaveLength(3);
    expect(doc.segments[0]).toMatchObject({
      index: 1,
      start: 1,
      end: 2,
      text: 'سلام کتاب من',
      originalText: 'سلام كتاب',
      edited: true,
      refined: false,
      speaker: 'S1',
      paragraphStart: true,
      timing: 'approx',
    });
    expect(doc.segments[0].words).toBeUndefined(); // includeWords defaults to false
    expect(doc.segments[1]).toMatchObject({ index: 2, start: 3, end: 3.8, refined: true, paragraphStart: false, edited: false });
    expect(doc.cues).toEqual([
      { index: 1, start: 1, end: 2, text: 'سلام كتاب من' },
      { index: 2, start: 3, end: 3.8, text: 'دنیا است.' },
    ]);
    expect(doc.text).toBe('سلام کتاب من\nدنیا است.\n\nپایان 3');
  });

  it('omits edit fields for the original variant and includes words when requested', () => {
    const doc = JSON.parse(buildJson(p, opts('json', { variant: 'original', includeWords: true, applyOffset: false, speakers: false })));
    expect(doc.variant).toBe('original');
    expect(doc.segments[0].text).toBe('سلام كتاب');
    expect(doc.segments[0]).not.toHaveProperty('edited');
    expect(doc.segments[0].words[0]).toEqual({ text: 'سلام', start: 0, end: 0.5 });
    expect(doc.segments[0].start).toBe(0);
    expect(doc.segments[0]).not.toHaveProperty('speaker');
    expect(doc.cues.map((c: { text: string }) => c.text).join(' ')).toContain('دنیا نیست.');
  });

  it('round-trips through JSON.parse with Persian digits and normalization when requested', () => {
    const doc = JSON.parse(buildJson(p, opts('json', { variant: 'edited', normalizePersian: true, persianDigits: true, useEditedCues: false, applyOffset: true })));
    expect(doc.cues[0].text).toBe('سلام کتاب من');
    expect(doc.cues.at(-1).text).toContain('۳');
    expect(doc.text).toContain('پایان ۳');
  });
});

describe('CSV export', () => {
  const p = makeProject();

  it('emits a header row and one row per segment with timestamps and speaker columns', () => {
    const csv = buildCsv(p, opts('csv'));
    const lines = csv.trimEnd().split('\n');
    expect(lines[0]).toBe('index,start,end,duration,start_seconds,end_seconds,text,original_text,edited,refined,speaker,paragraph_start');
    expect(lines).toHaveLength(4);
    expect(lines[1]).toBe('1,00:00:01.000,00:00:02.000,1,1,2,سلام کتاب من,سلام كتاب,true,false,S1,true');
    expect(lines[2]).toBe('2,00:00:03.000,00:00:03.800,0.8,3,3.8,دنیا است.,دنیا است.,false,true,S2,false');
    expect(lines[3]).toBe('3,00:00:06.000,00:00:06.700,0.7,6,6.7,پایان 3,پایان 3,false,false,S1,true');
  });

  it('quotes cells containing commas, quotes or newlines (RFC 4180)', () => {
    const tricky = makeProject();
    tricky.segments[1] = updateSegmentText(tricky.segments[1], 'hello, "world"');
    const csv = buildCsv(tricky, opts('csv', { timestamps: false, speakers: false, variant: 'edited' }));
    expect(csv.split('\n')[0]).toBe('index,text,original_text,edited,refined');
    expect(csv).toContain('2,"hello, ""world""",دنیا است.,true,true');
  });

  it('drops timestamp/speaker/edit columns when not applicable', () => {
    const csv = buildCsv(p, opts('csv', { variant: 'original', timestamps: false, speakers: false }));
    expect(csv.trimEnd().split('\n')).toEqual(['index,text', '1,سلام كتاب', '2,دنیا نیست.', '3,پایان 3']);
  });
});

describe('subtitle exports (SRT / WebVTT / SBV)', () => {
  const p = makeProject();

  it('exports custom cues for the edited variant and applies the project offset', () => {
    const srt = renderExport(p, opts('srt'));
    expect(srt).toBe('1\n00:00:01,000 --> 00:00:02,000\nسلام كتاب من\n\n2\n00:00:03,000 --> 00:00:03,800\nدنیا است.\n');
    const vtt = renderExport(p, opts('vtt'));
    expect(vtt.startsWith('WEBVTT\n\n1\n')).toBe(false);
    expect(vtt).toBe('WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nسلام كتاب من\n\n00:00:03.000 --> 00:00:03.800\nدنیا است.\n');
    const sbv = renderExport(p, opts('sbv'));
    expect(sbv).toBe('0:00:01.000,0:00:02.000\nسلام كتاب من\n\n0:00:03.000,0:00:03.800\nدنیا است.\n');
  });

  it('respects applyOffset=false, normalization/digits and generated cues', () => {
    const srt = renderExport(p, opts('srt', { applyOffset: false, normalizePersian: true }));
    expect(srt).toContain('00:00:00,000 --> 00:00:01,000\nسلام کتاب من\n');
    const generated = renderExport(p, opts('srt', { applyOffset: false, useEditedCues: false, persianDigits: true, normalizePersian: true }));
    expect(generated).toContain('پایان ۳');
    expect(generated).not.toContain('۳,');
    // 0.7 s of speech is padded to the 0.8 s minimum cue duration, then 0.35 s of reading hold is added
    expect(generated).toMatch(/00:00:05,000 --> 00:00:06,150\nپایان ۳/);
  });

  it('exports original cues/text for the original variant', () => {
    const vtt = renderExport(p, opts('vtt', { variant: 'original', applyOffset: false }));
    expect(vtt).toContain('سلام كتاب');
    expect(vtt).toContain('دنیا نیست.');
    expect(vtt).not.toContain('کتاب من');
    const srtOrig = renderExport(p, opts('srt', { variant: 'original', applyOffset: false, normalizePersian: true }));
    expect(srtOrig).toContain('سلام کتاب');
  });
});

describe('buildExport / file names / previews', () => {
  const p = makeProject();

  it('derives file names, MIME types and blobs for every format', async () => {
    const expected = {
      txt: ['txt', 'text/plain;charset=utf-8'],
      md: ['md', 'text/markdown;charset=utf-8'],
      json: ['json', 'application/json;charset=utf-8'],
      csv: ['csv', 'text/csv;charset=utf-8'],
      srt: ['srt', 'application/x-subrip;charset=utf-8'],
      vtt: ['vtt', 'text/vtt;charset=utf-8'],
      sbv: ['sbv', 'text/plain;charset=utf-8'],
    } as const;
    for (const format of Object.keys(expected) as Array<keyof typeof expected>) {
      const res = buildExport(p, opts(format));
      expect(res.fileName.endsWith('.' + expected[format][0]), format).toBe(true);
      expect(res.mime).toBe(expected[format][1]);
      expect(res.blob.type).toBe(expected[format][1]);
      expect(await res.blob.text()).toBe(res.text);
      expect(res.text.length, format).toBeGreaterThan(0);
    }
    expect(buildExport(p, opts('srt', { baseName: 'my / subs' })).fileName).toBe('my _ subs.srt');
  });

  it('defaultBaseName strips the extension and sanitizes; projectSnippet returns the first text', () => {
    expect(defaultBaseName(p)).toBe('sample clip');
    expect(defaultBaseName({ ...p, source: { ...p.source, name: '' }, name: 'a:b' })).toBe('a_b');
    expect(projectSnippet(p)).toBe('سلام کتاب من');
    expect(projectSnippet({ ...p, segments: [] })).toBe('');
  });
});
