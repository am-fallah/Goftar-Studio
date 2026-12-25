// Unit tests: local project persistence (IndexedDB via fake-indexeddb), import/export validation and OPFS fallbacks.

import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import {
  deleteAllProjects,
  deleteProject,
  duplicateProject,
  getAllProjects,
  getProject,
  importProjectJson,
  listProjectSummaries,
  mediaKeyFor,
  opfsSupported,
  parseProjectImport,
  putProject,
  readMediaFromOpfs,
  saveMediaToOpfs,
  serializeProject,
  summarizeProject,
  validateProject,
} from '../../src/lib/projects/store';
import { DEFAULT_CUE_SETTINGS, DEFAULT_SETTINGS, type Project } from '../../src/lib/types';
import { segmentsFromWords, updateSegmentText } from '../../src/lib/text/segment';

function makeProject(id: string, patch: Partial<Project> = {}): Project {
  const segs = segmentsFromWords([
    { text: 'سلام', start: 0, end: 0.5 },
    { text: 'دنیا', start: 0.5, end: 1 },
    { text: '\n\n', start: 1, end: 1 },
    { text: 'پایان', start: 1.5, end: 2 },
  ]);
  return {
    schema: 1,
    id,
    name: `Project ${id}`,
    createdAt: 1000,
    updatedAt: 2000,
    status: 'ready',
    source: { kind: 'audio', name: 'sample.wav', mimeType: 'audio/wav', size: 32000, duration: 2, persisted: false },
    language: { mode: 'auto', code: 'fa', detected: 'fa', confidence: 0.9, asr: 'fa' },
    config: { modelId: 'fa', quality: 'balanced', hints: '' },
    segments: segs,
    originalSegments: segs.map((s) => ({ ...s })),
    transcribed: true,
    refined: false,
    cues: null,
    cueSettings: { ...DEFAULT_CUE_SETTINGS },
    offset: 0,
    ...patch,
  };
}

beforeEach(async () => {
  await deleteAllProjects();
});

describe('project store (IndexedDB)', () => {
  it('saves a project and returns it together with its summary', async () => {
    const p = makeProject('a');
    await putProject(p);
    expect(await getProject('a')).toEqual(p);
    const rows = await listProjectSummaries();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      id: 'a',
      name: 'Project a',
      status: 'ready',
      duration: 2,
      words: 3, // formatting tokens are not counted
      kind: 'audio',
      language: 'fa',
      snippet: 'سلام دنیا',
      hasMedia: false,
    });
  });

  it('summarizeProject prefers ASR language, falls back to detected/code, and flags stored media', () => {
    const p = makeProject('s', {
      language: { mode: 'auto', code: 'en', detected: 'fa' },
      source: { kind: 'video', name: 'v.mp4', mimeType: 'video/mp4', size: 10, duration: 9, persisted: true, mediaKey: 'k' },
    });
    expect(summarizeProject(p)).toMatchObject({ language: 'fa', hasMedia: true, kind: 'video', duration: 9 });
    expect(summarizeProject({ ...p, language: { mode: 'manual', code: 'de' }, segments: [] })).toMatchObject({ language: 'de', snippet: '', words: 0 });
  });

  it('updates in place and sorts summaries by most recently updated', async () => {
    await putProject(makeProject('a', { updatedAt: 100 }));
    await putProject(makeProject('b', { updatedAt: 300 }));
    await putProject(makeProject('a', { updatedAt: 500, name: 'Renamed' }));
    const rows = await listProjectSummaries();
    expect(rows.map((r) => r.id)).toEqual(['a', 'b']);
    expect(rows[0].name).toBe('Renamed');
    expect(await getAllProjects()).toHaveLength(2);
    expect((await getProject('a'))?.name).toBe('Renamed');
  });

  it('skipSummary leaves the summary index untouched', async () => {
    await putProject(makeProject('a'));
    await putProject(makeProject('a', { name: 'Draft name', status: 'transcribing' }), { skipSummary: true });
    const rows = await listProjectSummaries();
    expect(rows[0].name).toBe('Project a');
    expect((await getProject('a'))?.name).toBe('Draft name');
  });

  it('deletes a single project without touching others', async () => {
    await putProject(makeProject('a'));
    await putProject(makeProject('b'));
    await deleteProject('a');
    expect(await getProject('a')).toBeNull();
    expect((await listProjectSummaries()).map((r) => r.id)).toEqual(['b']);
    await deleteProject('does-not-exist'); // no-op
    expect(await getAllProjects()).toHaveLength(1);
  });

  it('duplicates a project with fresh ids, a "(copy)" name and no stored media reference', async () => {
    const src = makeProject('a', {
      cues: [{ id: 'c1', start: 0, end: 1, text: 'سلام' }],
      source: { kind: 'recording', name: 'rec.wav', mimeType: 'audio/wav', size: 10, duration: 2, persisted: true, mediaKey: 'a__rec.wav' },
    });
    await putProject(src);
    const copy = await duplicateProject('a');
    expect(copy).not.toBeNull();
    expect(copy!.id).not.toBe('a');
    expect(copy!.name).toBe('Project a (copy)');
    expect(copy!.source.persisted).toBe(false);
    expect(copy!.source.mediaKey).toBeUndefined();
    expect(copy!.segments.map((s) => s.id)).not.toEqual(src.segments.map((s) => s.id));
    expect(copy!.cues![0].id).not.toBe('c1');
    expect(copy!.segments.map((s) => s.text)).toEqual(src.segments.map((s) => s.text));
    expect(await getProject(copy!.id)).toEqual(copy);
    expect((await listProjectSummaries()).map((r) => r.id).sort()).toEqual(['a', copy!.id].sort());
    expect(await duplicateProject('missing')).toBeNull();
  });

  it('deleteAllProjects clears documents and summaries', async () => {
    await putProject(makeProject('a'));
    await putProject(makeProject('b'));
    await deleteAllProjects();
    expect(await getAllProjects()).toEqual([]);
    expect(await listProjectSummaries()).toEqual([]);
  });
});

describe('project JSON import / export', () => {
  it('serializeProject produces a versioned envelope with media references stripped', () => {
    const p = makeProject('a', { source: { kind: 'audio', name: 'x.wav', mimeType: 'audio/wav', size: 5, duration: 1, persisted: true, mediaKey: 'a__x.wav' } });
    const env = JSON.parse(serializeProject(p));
    expect(env.schema).toBe('goftar.project.v1');
    expect(env.mediaIncluded).toBe(false);
    expect(env.project.id).toBe('a');
    expect(env.project.source.persisted).toBe(false);
    expect(env.project.source.mediaKey).toBeUndefined();
    expect(typeof env.exportedAt).toBe('string');
  });

  it('round-trips through parseProjectImport preserving text, edits, cues and settings', () => {
    const p = makeProject('a');
    p.segments[0] = updateSegmentText(p.segments[0], 'سلام ویرایش‌شده');
    p.segments[0].speaker = 'S1';
    p.cues = [{ id: 'c1', start: 0, end: 1, text: 'سلام' }];
    p.offset = 0.25;
    p.notes = 'یادداشت';
    const back = parseProjectImport(serializeProject(p));
    // The validator canonicalizes optional fields (e.g. paraBreakBefore=true is represented by omission), so a
    // round-trip is proven by comparing with the canonical form and by checking the fields that matter directly.
    expect(back).toEqual(validateProject(JSON.parse(JSON.stringify(p))));
    expect(back.id).toBe('a');
    expect(back.segments[0]).toMatchObject({ text: 'سلام ویرایش‌شده', originalText: 'سلام دنیا', edited: true, speaker: 'S1', timing: 'approx' });
    // both source segments start a paragraph ("\n\n" precedes the second one); true is canonically stored as omitted
    expect(back.segments[0].paraBreakBefore).not.toBe(false);
    expect(back.segments[1].paraBreakBefore).not.toBe(false);
    expect(back.originalSegments.map((s) => s.text)).toEqual(['سلام دنیا', 'پایان']);
    expect(back.originalSegments[1].paraBreakBefore).not.toBe(false);
    expect(back.cues).toEqual(p.cues);
    expect(back.offset).toBe(0.25);
    expect(back.notes).toBe('یادداشت');
  });

  it('validates untrusted input and fills safe defaults', () => {
    const minimal = validateProject({ name: '  ', segments: [{ text: 'سلام', start: 0, end: '1.5', words: [{ text: 'سلام', start: 0, end: 1 }, { bad: true }] }], source: {} });
    expect(minimal.name).toBe('Imported project');
    expect(minimal.id).toMatch(/^prj_/);
    expect(minimal.status).toBe('ready');
    expect(minimal.segments[0]).toMatchObject({ text: 'سلام', start: 0, end: 1.5, originalText: 'سلام', edited: false, timing: 'exact' });
    expect(minimal.segments[0].words).toEqual([{ text: 'سلام', start: 0, end: 1 }]);
    expect(minimal.source).toMatchObject({ kind: 'audio', persisted: false });
    expect(minimal.language.code).toBe('en');
    expect(minimal.config).toEqual({ modelId: 'en-ru-uk', quality: 'balanced', hints: '' });
    expect(minimal.cueSettings).toEqual(DEFAULT_CUE_SETTINGS);
    expect(minimal.cues).toBeNull();

    const plain = validateProject({ name: 'Direct', segments: [], source: { kind: 'video', name: 'v.mp4' } });
    expect(plain.status).toBe('draft');
    const withCues = validateProject({ name: 'C', segments: [], source: {}, cues: [{ start: 2, end: 1, text: 5 }] });
    expect(withCues.cues![0]).toMatchObject({ start: 2, end: 2, text: '5' });
  });

  it('never marks an imported project as resumable ("transcribing")', () => {
    const p = makeProject('t', { status: 'transcribing' });
    expect(validateProject({ project: p }).status).toBe('ready');
    const empty = makeProject('t2', { status: 'transcribing', segments: [] });
    expect(validateProject({ project: empty }).status).toBe('draft');
  });

  it('rejects malformed project files with readable messages', () => {
    expect(() => parseProjectImport('not json')).toThrow(/not valid JSON/);
    expect(() => validateProject(null)).toThrow(/not a JSON object/);
    expect(() => validateProject({ name: 5, segments: [], source: {} })).toThrow(/missing required fields/);
    expect(() => validateProject({ name: 'x', segments: 'nope', source: {} })).toThrow(/missing required fields/);
    expect(() => validateProject({ name: 'x', segments: [] })).toThrow(/missing required fields/);
  });

  it('importProjectJson assigns a fresh id when the id already exists and persists the project', async () => {
    const p = makeProject('dup');
    await putProject(p);
    const imported = await importProjectJson(serializeProject(makeProject('dup', { name: 'Imported copy' })));
    expect(imported.id).not.toBe('dup');
    expect(imported.name).toBe('Imported copy');
    expect(await getProject('dup')).not.toBeNull();
    expect(await getProject(imported.id)).toEqual(imported);
    const fresh = await importProjectJson(serializeProject(makeProject('new-id')));
    expect(fresh.id).toBe('new-id');
    expect((await listProjectSummaries()).length).toBe(3);
  });
});

describe('OPFS media helpers fall back gracefully without OPFS', () => {
  it('builds filesystem-safe keys', () => {
    expect(mediaKeyFor('prj_1', 'my file (1).mp3')).toBe('prj_1__my_file__1_.mp3');
    expect(mediaKeyFor('prj_1', 'a/b\\c:d.wav')).toBe('prj_1__a_b_c_d.wav');
    expect(mediaKeyFor('prj_1', 'x'.repeat(200))).toBe('prj_1__' + 'x'.repeat(80));
  });

  it('reports unsupported OPFS instead of throwing', async () => {
    expect(await opfsSupported()).toBe(false);
    const res = await saveMediaToOpfs('k', new Blob(['hello']));
    expect(res.persisted).toBe(false);
    expect(res.error).toMatch(/Origin Private File System/);
    expect(await readMediaFromOpfs('k')).toBeNull();
  });
});

describe('defaults sanity', () => {
  it('default settings keep media locally within a bounded size', () => {
    expect(DEFAULT_SETTINGS.keepSourceMedia).toBe(true);
    expect(DEFAULT_SETTINGS.keepMediaMaxMb).toBeGreaterThan(0);
    expect(DEFAULT_SETTINGS.uiLang).toBe('en');
    expect(DEFAULT_SETTINGS.uiLang).toBe('en' as const);
  });
});
