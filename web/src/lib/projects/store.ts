// Project persistence: IndexedDB for project documents + lightweight summaries, OPFS for optional source media.
// Nothing here talks to a network. Deleting a project also removes its OPFS media.

import type { Project, ProjectSummary, Segment } from '../types';
import { DEFAULT_CUE_SETTINGS } from '../types';
import { countWords } from '../text/segment';
import { uid } from '../util';

const DB_NAME = 'goftar-projects';
const DB_VERSION = 1;
const PROJECTS = 'projects';
const SUMMARIES = 'summaries';
const MEDIA_DIR = 'goftar-media';

let dbPromise: Promise<IDBDatabase> | null = null;

// Change notification: anything that writes projects (batch controller, Studio autosave, Live, imports, deletes)
// triggers a refresh of the in-memory project summaries so Home / Projects never show a stale list.
const changeListeners = new Set<() => void>();
export function onProjectsChanged(cb: () => void): () => void {
  changeListeners.add(cb);
  return () => changeListeners.delete(cb);
}
function emitChanged(): void {
  for (const cb of changeListeners) {
    try {
      cb();
    } catch {
      // a listener failing must not break the write that succeeded
    }
  }
}

function openDb(): Promise<IDBDatabase> {
  if (dbPromise) return dbPromise;
  dbPromise = new Promise<IDBDatabase>((resolve, reject) => {
    if (typeof indexedDB === 'undefined') {
      reject(new Error('IndexedDB is not available in this browser context'));
      return;
    }
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains(PROJECTS)) db.createObjectStore(PROJECTS, { keyPath: 'id' });
      if (!db.objectStoreNames.contains(SUMMARIES)) db.createObjectStore(SUMMARIES, { keyPath: 'id' });
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error ?? new Error('could not open projects database'));
  });
  return dbPromise;
}

function idbReq<T>(req: IDBRequest<T>): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error ?? new Error('IndexedDB request failed'));
  });
}

function txDone(tx: IDBTransaction): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error ?? new Error('IndexedDB transaction failed'));
    tx.onabort = () => reject(tx.error ?? new Error('IndexedDB transaction aborted'));
  });
}

export function summarizeProject(p: Project): ProjectSummary {
  const first: Segment | undefined = p.segments.find((s) => s.text.trim());
  return {
    id: p.id,
    name: p.name,
    createdAt: p.createdAt,
    updatedAt: p.updatedAt,
    status: p.status,
    duration: p.source.duration,
    words: countWords(p.segments),
    kind: p.source.kind,
    language: p.language.asr || p.language.detected || p.language.code || '',
    snippet: (first?.text ?? '').replace(/\s+/g, ' ').slice(0, 140),
    hasMedia: Boolean(p.source.persisted && p.source.mediaKey),
  };
}

export async function listProjectSummaries(): Promise<ProjectSummary[]> {
  const db = await openDb();
  const tx = db.transaction(SUMMARIES, 'readonly');
  const rows = (await idbReq(tx.objectStore(SUMMARIES).getAll())) as ProjectSummary[];
  return rows.sort((a, b) => b.updatedAt - a.updatedAt);
}

export async function getProject(id: string): Promise<Project | null> {
  const db = await openDb();
  const tx = db.transaction(PROJECTS, 'readonly');
  const p = (await idbReq(tx.objectStore(PROJECTS).get(id))) as Project | undefined;
  return p ?? null;
}

export async function getAllProjects(): Promise<Project[]> {
  const db = await openDb();
  const tx = db.transaction(PROJECTS, 'readonly');
  return (await idbReq(tx.objectStore(PROJECTS).getAll())) as Project[];
}

export async function putProject(project: Project, opts: { skipSummary?: boolean } = {}): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([PROJECTS, SUMMARIES], 'readwrite');
  tx.objectStore(PROJECTS).put(project);
  if (!opts.skipSummary) tx.objectStore(SUMMARIES).put(summarizeProject(project));
  try {
    await txDone(tx);
  } catch (err) {
    if (err instanceof DOMException && err.name === 'QuotaExceededError') {
      throw new Error('Browser storage is full. Delete old projects or remove stored media, then try again.');
    }
    throw err;
  }
  emitChanged();
}

export async function deleteProject(id: string): Promise<void> {
  const db = await openDb();
  const existing = await getProject(id);
  const tx = db.transaction([PROJECTS, SUMMARIES], 'readwrite');
  tx.objectStore(PROJECTS).delete(id);
  tx.objectStore(SUMMARIES).delete(id);
  await txDone(tx);
  if (existing?.source.mediaKey) await deleteMediaFromOpfs(existing.source.mediaKey);
  // Orphan sweep: remove any media file belonging to this project (key prefix).
  await deleteMediaByPrefix(`${id}__`);
  emitChanged();
}

export async function deleteAllProjects(): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([PROJECTS, SUMMARIES], 'readwrite');
  tx.objectStore(PROJECTS).clear();
  tx.objectStore(SUMMARIES).clear();
  await txDone(tx);
  await clearMediaOpfs();
  emitChanged();
}

export async function duplicateProject(id: string): Promise<Project | null> {
  const src = await getProject(id);
  if (!src) return null;
  const now = Date.now();
  const copy: Project = {
    ...structuredCloneSafe(src),
    id: uid('prj'),
    name: `${src.name} (copy)`,
    createdAt: now,
    updatedAt: now,
    // Media is not duplicated on disk; the copy has no attached media and falls back to a fresh file pick.
    source: { ...src.source, persisted: false, mediaKey: undefined },
  };
  copy.segments = copy.segments.map((s) => ({ ...s, id: uid('seg') }));
  copy.originalSegments = copy.originalSegments.map((s) => ({ ...s, id: uid('seg') }));
  if (copy.cues) copy.cues = copy.cues.map((c) => ({ ...c, id: uid('cue') }));
  await putProject(copy);
  return copy;
}

function structuredCloneSafe<T>(v: T): T {
  return typeof structuredClone === 'function' ? structuredClone(v) : (JSON.parse(JSON.stringify(v)) as T);
}

// ---- OPFS media storage -----------------------------------------------------------------------------------------

interface OpfsDir {
  getFileHandle(name: string, opts?: { create?: boolean }): Promise<{ createWritable(): Promise<{ write(data: Blob): Promise<void>; close(): Promise<void> }>; getFile(): Promise<File> }>;
  removeEntry(name: string): Promise<void>;
  entries(): AsyncIterable<[string, { kind: 'file' | 'directory' }]>;
}

async function getMediaDir(create: boolean): Promise<OpfsDir | null> {
  try {
    if (typeof navigator === 'undefined' || !navigator.storage?.getDirectory) return null;
    const root = await navigator.storage.getDirectory();
    return (await root.getDirectoryHandle(MEDIA_DIR, { create })) as unknown as OpfsDir;
  } catch {
    return null;
  }
}

export function mediaKeyFor(projectId: string, name: string): string {
  const safe = name.replace(/[^A-Za-z0-9._-]/g, '_').slice(-80);
  return `${projectId}__${safe}`;
}

export async function opfsSupported(): Promise<boolean> {
  return (await getMediaDir(true)) !== null;
}

export interface SaveMediaResult {
  persisted: boolean;
  mediaKey?: string;
  error?: string;
}

/** Try to persist source media in OPFS. Returns persisted=false with a reason when unavailable or full. */
export async function saveMediaToOpfs(key: string, blob: Blob): Promise<SaveMediaResult> {
  const dir = await getMediaDir(true);
  if (!dir) return { persisted: false, error: 'This browser does not provide the Origin Private File System.' };
  try {
    const fh = await dir.getFileHandle(key, { create: true });
    const w = await fh.createWritable();
    await w.write(blob);
    await w.close();
    return { persisted: true, mediaKey: key };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    return { persisted: false, error: msg };
  }
}

export async function readMediaFromOpfs(key: string): Promise<File | null> {
  const dir = await getMediaDir(false);
  if (!dir) return null;
  try {
    const fh = await dir.getFileHandle(key);
    return await fh.getFile();
  } catch {
    return null;
  }
}

export async function deleteMediaFromOpfs(key: string): Promise<void> {
  const dir = await getMediaDir(false);
  if (!dir) return;
  try {
    await dir.removeEntry(key);
  } catch {
    /* already gone */
  }
}

async function deleteMediaByPrefix(prefix: string): Promise<void> {
  const dir = await getMediaDir(false);
  if (!dir) return;
  try {
    const names: string[] = [];
    for await (const [name, handle] of dir.entries()) {
      if (handle.kind === 'file' && name.startsWith(prefix)) names.push(name);
    }
    for (const n of names) {
      try {
        await dir.removeEntry(n);
      } catch {
        /* ignore */
      }
    }
  } catch {
    /* ignore */
  }
}

export async function clearMediaOpfs(): Promise<void> {
  const dir = await getMediaDir(false);
  if (!dir) return;
  try {
    const names: string[] = [];
    for await (const [name, handle] of dir.entries()) {
      if (handle.kind === 'file') names.push(name);
    }
    for (const n of names) {
      try {
        await dir.removeEntry(n);
      } catch {
        /* ignore */
      }
    }
  } catch {
    /* ignore */
  }
}

export async function mediaOpfsUsage(): Promise<{ files: number; bytes: number }> {
  const dir = await getMediaDir(false);
  if (!dir) return { files: 0, bytes: 0 };
  let files = 0;
  let bytes = 0;
  try {
    for await (const [, handle] of dir.entries()) {
      if (handle.kind !== 'file') continue;
      files++;
    }
    // Sizes need each file handle; re-iterate names.
    for await (const [name, handle] of dir.entries()) {
      if (handle.kind !== 'file') continue;
      try {
        const fh = await dir.getFileHandle(name);
        const f = await fh.getFile();
        bytes += f.size;
      } catch {
        /* ignore */
      }
    }
  } catch {
    /* ignore */
  }
  return { files, bytes };
}

// ---- project import / export (JSON) -----------------------------------------------------------------------------

export interface ProjectExport {
  schema: 'goftar.project.v1';
  exportedAt: string;
  project: Project;
  mediaIncluded: false;
}

export function serializeProject(project: Project): string {
  const payload: ProjectExport = {
    schema: 'goftar.project.v1',
    exportedAt: new Date().toISOString(),
    project: {
      ...project,
      source: { ...project.source, persisted: false, mediaKey: undefined },
    },
    mediaIncluded: false,
  };
  return JSON.stringify(payload, null, 2) + '\n';
}

/** Validate and normalize a project parsed from untrusted JSON. Throws with a readable message when invalid. */
export function validateProject(raw: unknown): Project {
  if (!raw || typeof raw !== 'object') throw new Error('Project file is not a JSON object.');
  const obj = raw as Record<string, unknown>;
  const p = (obj.project ?? obj) as Partial<Project>;
  if (!p || typeof p !== 'object') throw new Error('Project file has no project data.');
  if (typeof p.name !== 'string' || !Array.isArray(p.segments) || !p.source || typeof p.source !== 'object') {
    throw new Error('Project file is missing required fields (name, segments, source).');
  }
  const now = Date.now();
  const segments: Segment[] = p.segments.map((s) => {
    const seg = s as Partial<Segment>;
    const words = Array.isArray(seg.words) ? seg.words.filter((w) => w && typeof w.text === 'string') : [];
    const start = Number(seg.start) || 0;
    const end = Math.max(start, Number(seg.end) || start);
    const text = typeof seg.text === 'string' ? seg.text : words.map((w) => w.text).join(' ');
    return {
      id: typeof seg.id === 'string' ? seg.id : uid('seg'),
      start,
      end,
      text,
      words: words.map((w) => ({ text: String(w.text), start: Number(w.start) || 0, end: Number(w.end) || 0, ...(w.join ? { join: true } : {}) })),
      edited: Boolean(seg.edited),
      originalText: typeof seg.originalText === 'string' ? seg.originalText : text,
      originalStart: Number(seg.originalStart) || start,
      originalEnd: Number(seg.originalEnd) || end,
      timing: seg.timing === 'approx' ? 'approx' : 'exact',
      ...(typeof seg.speaker === 'string' && seg.speaker ? { speaker: seg.speaker } : {}),
      ...(seg.paraBreakBefore === false ? { paraBreakBefore: false } : {}),
      ...(seg.refined ? { refined: true } : {}),
    };
  });
  const originalSegments: Segment[] = Array.isArray(p.originalSegments)
    ? p.originalSegments.map((s) => {
        const seg = s as Partial<Segment>;
        const start = Number(seg.start) || 0;
        const end = Math.max(start, Number(seg.end) || start);
        const text = typeof seg.text === 'string' ? seg.text : '';
        return {
          id: typeof seg.id === 'string' ? seg.id : uid('seg'),
          start,
          end,
          text,
          words: Array.isArray(seg.words) ? seg.words.map((w) => ({ text: String(w.text), start: Number(w.start) || 0, end: Number(w.end) || 0, ...(w.join ? { join: true } : {}) })) : [],
          edited: false,
          originalText: text,
          originalStart: start,
          originalEnd: end,
          timing: 'exact' as const,
          ...(seg.paraBreakBefore === false ? { paraBreakBefore: false } : {}),
        };
      })
    : [];
  const src = p.source as Partial<Project['source']>;
  const project: Project = {
    schema: 1,
    id: typeof p.id === 'string' && p.id ? p.id : uid('prj'),
    name: p.name.trim() || 'Imported project',
    createdAt: Number(p.createdAt) || now,
    updatedAt: Number(p.updatedAt) || now,
    status: p.status === 'ready' || p.status === 'error' || p.status === 'transcribing' ? p.status : segments.length ? 'ready' : 'draft',
    source: {
      kind: src.kind === 'video' || src.kind === 'recording' ? src.kind : 'audio',
      name: typeof src.name === 'string' ? src.name : 'imported',
      mimeType: typeof src.mimeType === 'string' ? src.mimeType : '',
      size: Number(src.size) || 0,
      duration: Number(src.duration) || (segments.length ? segments[segments.length - 1].end : 0),
      persisted: false,
      container: typeof src.container === 'string' ? src.container : undefined,
      usedFallback: Boolean(src.usedFallback),
    },
    language: {
      mode: p.language?.mode === 'manual' ? 'manual' : 'auto',
      code: typeof p.language?.code === 'string' ? p.language.code : 'en',
      ...(typeof p.language?.detected === 'string' ? { detected: p.language.detected } : {}),
      ...(typeof p.language?.confidence === 'number' ? { confidence: p.language.confidence } : {}),
      ...(typeof p.language?.asr === 'string' ? { asr: p.language.asr } : {}),
    },
    config: {
      modelId: typeof p.config?.modelId === 'string' ? p.config.modelId : 'en-ru-uk',
      quality: p.config?.quality === 'fast' || p.config?.quality === 'accurate' ? p.config.quality : 'balanced',
      hints: typeof p.config?.hints === 'string' ? p.config.hints : '',
    },
    segments,
    originalSegments,
    transcribed: Boolean(p.transcribed || segments.length),
    refined: Boolean(p.refined),
    cues: Array.isArray(p.cues)
      ? p.cues.map((c) => ({
          id: typeof c.id === 'string' ? c.id : uid('cue'),
          start: Number(c.start) || 0,
          end: Math.max(Number(c.start) || 0, Number(c.end) || 0),
          text: String(c.text ?? ''),
        }))
      : null,
    cueSettings: { ...DEFAULT_CUE_SETTINGS, ...(typeof p.cueSettings === 'object' && p.cueSettings ? p.cueSettings : {}) },
    offset: Number(p.offset) || 0,
    ...(p.stats && typeof p.stats === 'object' ? { stats: p.stats } : {}),
    ...(typeof p.error === 'string' ? { error: p.error } : {}),
    ...(typeof p.notes === 'string' ? { notes: p.notes } : {}),
  };
  // A project that was "transcribing" when exported cannot resume; mark it ready if it has text, else draft.
  if (project.status === 'transcribing') project.status = project.segments.length ? 'ready' : 'draft';
  return project;
}

export function parseProjectImport(text: string): Project {
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    throw new Error('The selected file is not valid JSON.');
  }
  return validateProject(raw);
}

/** Import a project from JSON, giving it a fresh id when an existing project already uses the id. */
export async function importProjectJson(text: string): Promise<Project> {
  const project = parseProjectImport(text);
  const existing = await getProject(project.id);
  if (existing) project.id = uid('prj');
  project.updatedAt = Date.now();
  await putProject(project);
  return project;
}
