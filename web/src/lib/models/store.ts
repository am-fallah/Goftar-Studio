// Local model storage (IndexedDB) and the download / verification / import manager.
//
// Installed language packs are stored UNCOMPRESSED in IndexedDB (the exact bytes the WASM runtime consumes).
// Integrity is always checked against the SHA-256 of the uncompressed bytes from the generated catalog, which is
// identical across every distribution source (bundled preview copy, Hugging Face, GitHub, custom mirror, local file).

import { UPSTREAM, type CatalogModel } from './catalog';
import { gunzipBuf } from '../engine/client';
import type { Settings } from '../types';
import { sha256Hex } from '../util';

export const BUNDLED_PREVIEW_MODELS: readonly string[] = ['fa', 'en-ru-uk'];

export interface ModelMeta {
  id: string;
  file: string;
  sha256: string;
  /** Uncompressed size in bytes */
  rawBytes: number;
  /** Compressed size in bytes as downloaded */
  gzBytes: number;
  nameEn: string;
  installedAt: number;
  source: string;
  sourceLabel: string;
}

export interface ModelRecord extends ModelMeta {
  data: ArrayBuffer;
}

const DB_NAME = 'goftar-models';
const DB_VERSION = 1;
const META_STORE = 'meta';
const BLOB_STORE = 'blobs';

let dbPromise: Promise<IDBDatabase> | null = null;
const listeners = new Set<() => void>();

export function onModelsChanged(cb: () => void): () => void {
  listeners.add(cb);
  return () => listeners.delete(cb);
}
function emitChanged(): void {
  for (const cb of listeners) cb();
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
      if (!db.objectStoreNames.contains(META_STORE)) db.createObjectStore(META_STORE, { keyPath: 'id' });
      if (!db.objectStoreNames.contains(BLOB_STORE)) db.createObjectStore(BLOB_STORE, { keyPath: 'id' });
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error ?? new Error('could not open model database'));
    req.onblocked = () => reject(new Error('model database is blocked by another tab'));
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

export async function listInstalledModels(): Promise<ModelMeta[]> {
  const db = await openDb();
  const tx = db.transaction(META_STORE, 'readonly');
  return (await idbReq(tx.objectStore(META_STORE).getAll())) as ModelMeta[];
}

export async function getModelMeta(id: string): Promise<ModelMeta | null> {
  const db = await openDb();
  const tx = db.transaction(META_STORE, 'readonly');
  return ((await idbReq(tx.objectStore(META_STORE).get(id))) as ModelMeta | undefined) ?? null;
}

export async function getModelData(id: string): Promise<ArrayBuffer | null> {
  const db = await openDb();
  const tx = db.transaction(BLOB_STORE, 'readonly');
  const rec = (await idbReq(tx.objectStore(BLOB_STORE).get(id))) as { id: string; data: ArrayBuffer } | undefined;
  return rec?.data ?? null;
}

/** Store an installed model (meta + bytes). */
export async function putModel(meta: ModelMeta, data: ArrayBuffer): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([META_STORE, BLOB_STORE], 'readwrite');
  tx.objectStore(META_STORE).put(meta);
  tx.objectStore(BLOB_STORE).put({ id: meta.id, data });
  try {
    await txDone(tx);
  } catch (err) {
    if (err instanceof DOMException && (err.name === 'QuotaExceededError' || err.name === 'NS_ERROR_DOM_QUOTA_REACHED')) {
      throw new Error('Not enough browser storage for this model. Free some space in Projects, or clear unused models in Models.');
    }
    throw err;
  }
  emitChanged();
}

/** Remove an installed model (subsequent loads fall back to the bundled preview copy or re-download). */
export async function deleteModel(id: string): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([META_STORE, BLOB_STORE], 'readwrite');
  tx.objectStore(META_STORE).delete(id);
  tx.objectStore(BLOB_STORE).delete(id);
  await txDone(tx);
  emitChanged();
}

/** Verify stored bytes against the catalog checksum; remove the record and return false when corrupted. */
export async function verifyInstalledModel(model: CatalogModel): Promise<boolean> {
  const data = await getModelData(model.id);
  if (!data) return false;
  if (data.byteLength !== model.rawBytes) {
    await deleteModel(model.id);
    return false;
  }
  const actual = await sha256Hex(data);
  // Re-hash over the whole buffer to be sure (sha256Hex hashes the full ArrayBuffer).
  if (actual !== model.sha256) {
    await deleteModel(model.id);
    return false;
  }
  return true;
}

// ---- storage estimates ------------------------------------------------------------------------------------------

export interface StorageEstimate {
  usage: number;
  quota: number;
  persisted: boolean;
  supported: boolean;
}

export async function estimateStorage(): Promise<StorageEstimate> {
  try {
    if (typeof navigator === 'undefined' || !navigator.storage?.estimate) {
      return { usage: 0, quota: 0, persisted: false, supported: false };
    }
    const est = await navigator.storage.estimate();
    let persisted = false;
    try {
      persisted = (await navigator.storage.persisted?.()) ?? false;
    } catch {
      persisted = false;
    }
    return { usage: est.usage ?? 0, quota: est.quota ?? 0, persisted, supported: true };
  } catch {
    return { usage: 0, quota: 0, persisted: false, supported: false };
  }
}

export async function requestPersistentStorage(): Promise<boolean> {
  try {
    if (!navigator.storage?.persist) return false;
    return await navigator.storage.persist();
  } catch {
    return false;
  }
}

/** Throw a friendly error when the estimated free space is not enough for a download of `incomingBytes`. */
export async function assertSpaceFor(incomingBytes: number): Promise<void> {
  const est = await estimateStorage();
  if (!est.supported || !est.quota) return;
  const free = est.quota - est.usage;
  // Budget: compressed download (~gzBytes) plus uncompressed storage; conservative 1.25x of uncompressed.
  const need = Math.ceil(incomingBytes * 1.25);
  if (free < need) {
    throw new Error(
      `Not enough storage: about ${(need / 1e6).toFixed(0)} MB is needed but only ${(Math.max(0, free) / 1e6).toFixed(0)} MB is free. ` +
        'Delete unused models or projects, or free disk space, then try again.',
    );
  }
}

// ---- sources & download ----------------------------------------------------------------------------------------

export interface ModelSource {
  url: string;
  label: string;
}

export const HF_BASE = `https://huggingface.co/${UPSTREAM.hfRepo}/resolve/${UPSTREAM.hfRevision}/models`;
export const GITHUB_BASE = `https://raw.githubusercontent.com/dkaraush/tinyasr/${UPSTREAM.commit}/models`;

export function modelSources(model: CatalogModel, settings: Pick<Settings, 'modelSourceMode' | 'customMirror' | 'useGithubMirror'>): ModelSource[] {
  const out: ModelSource[] = [];
  if (settings.modelSourceMode !== 'remote') out.push({ url: `/models/${model.gzFile}`, label: 'bundled preview copy' });
  if (settings.modelSourceMode !== 'local') {
    const custom = settings.customMirror.trim();
    if (custom) out.push({ url: `${custom.replace(/\/+$/, '')}/${model.gzFile}`, label: 'custom mirror' });
    out.push({ url: `${HF_BASE}/${model.gzFile}`, label: 'Hugging Face (TelegramMessenger/TinyASR)' });
    if (settings.useGithubMirror) out.push({ url: `${GITHUB_BASE}/${model.gzFile}`, label: 'GitHub (dkaraush/tinyasr)' });
  }
  return out;
}

export type InstallPhase = 'download' | 'decompress' | 'verify' | 'store' | 'done';

export interface InstallProgress {
  modelId: string;
  phase: InstallPhase;
  loaded: number;
  total: number;
  sourceLabel: string;
  attempt: number;
}

/** Decompress (when gzipped) and verify uncompressed bytes against the catalog; throws on mismatch. */
export async function verifyAndPrepare(model: CatalogModel, compressed: ArrayBuffer): Promise<ArrayBuffer> {
  let raw: ArrayBuffer;
  try {
    raw = await gunzipBuf(compressed);
  } catch {
    throw new Error('The downloaded file is not valid gzip data.');
  }
  if (raw.byteLength !== model.rawBytes) {
    throw new Error(`Unexpected model size: expected ${model.rawBytes} bytes after unpacking, got ${raw.byteLength}.`);
  }
  const actual = await sha256Hex(raw);
  if (actual !== model.sha256) {
    throw new Error(`Integrity check failed: SHA-256 ${actual.slice(0, 12)}… does not match the pinned ${model.sha256.slice(0, 12)}…`);
  }
  return raw;
}

async function fetchSource(
  source: ModelSource,
  model: CatalogModel,
  onProgress: (p: { phase: 'download'; loaded: number; total: number }) => void,
  signal?: AbortSignal,
): Promise<ArrayBuffer> {
  let res: Response;
  try {
    res = await fetch(source.url, { signal, cache: 'no-store' });
  } catch (err) {
    if (signal?.aborted) throw new DOMException('Download cancelled', 'AbortError');
    throw new Error(`network error (${err instanceof Error ? err.message : String(err)})`);
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const total = Number(res.headers.get('content-length')) || model.gzBytes;
  onProgress({ phase: 'download', loaded: 0, total });
  if (!res.body) {
    const buf = await res.arrayBuffer();
    onProgress({ phase: 'download', loaded: buf.byteLength, total });
    return buf;
  }
  const reader = res.body.getReader();
  const parts: Uint8Array[] = [];
  let loaded = 0;
  let lastEmit = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value) {
      parts.push(value);
      loaded += value.byteLength;
      const now = performance.now();
      if (now - lastEmit > 80) {
        lastEmit = now;
        onProgress({ phase: 'download', loaded, total });
      }
    }
  }
  onProgress({ phase: 'download', loaded, total });
  const out = new Uint8Array(loaded);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.byteLength;
  }
  return out.buffer;
}

export interface InstallResult {
  meta: ModelMeta;
  sourceLabel: string;
}

/**
 * Download (trying each configured source in order), decompress, verify and store a language pack.
 * Local import is handled by `installModelFromFile`.
 */
export async function installModel(
  model: CatalogModel,
  settings: Settings,
  onProgress: (p: InstallProgress) => void,
  signal?: AbortSignal,
): Promise<InstallResult> {
  const sources = modelSources(model, settings);
  if (!sources.length) throw new Error('No model sources are configured. Enable remote downloads or bundle the pack in /models.');
  await assertSpaceFor(model.rawBytes);
  const errors: string[] = [];
  for (let i = 0; i < sources.length; i++) {
    const source = sources[i];
    if (signal?.aborted) throw new DOMException('Download cancelled', 'AbortError');
    const base: Omit<InstallProgress, 'phase' | 'loaded' | 'total'> = { modelId: model.id, sourceLabel: source.label, attempt: i + 1 };
    try {
      const compressed = await fetchSource(source, model, ({ loaded, total }) => onProgress({ ...base, phase: 'download', loaded, total }), signal);
      onProgress({ ...base, phase: 'decompress', loaded: compressed.byteLength, total: model.gzBytes });
      const raw = await verifyAndPrepare(model, compressed);
      onProgress({ ...base, phase: 'verify', loaded: model.rawBytes, total: model.rawBytes });
      const meta: ModelMeta = {
        id: model.id,
        file: model.file,
        sha256: model.sha256,
        rawBytes: model.rawBytes,
        gzBytes: compressed.byteLength,
        nameEn: model.nameEn,
        installedAt: Date.now(),
        source: source.url,
        sourceLabel: source.label,
      };
      onProgress({ ...base, phase: 'store', loaded: model.rawBytes, total: model.rawBytes });
      await putModel(meta, raw);
      onProgress({ ...base, phase: 'done', loaded: model.rawBytes, total: model.rawBytes });
      return { meta, sourceLabel: source.label };
    } catch (err) {
      if (err instanceof DOMException && err.name === 'AbortError') throw err;
      const message = err instanceof Error ? err.message : String(err);
      errors.push(`${source.label}: ${message}`);
    }
  }
  throw new Error(`Could not install ${model.nameEn} from any source.\n${errors.map((e) => `• ${e}`).join('\n')}`);
}

/** Install from a local `.tzf` / `.tzf.gz` file the user picked. Verifies the pinned checksum. */
export async function installModelFromFile(model: CatalogModel, file: Blob): Promise<InstallResult> {
  const compressed = await file.arrayBuffer();
  const raw = await verifyAndPrepare(model, compressed);
  const meta: ModelMeta = {
    id: model.id,
    file: model.file,
    sha256: model.sha256,
    rawBytes: model.rawBytes,
    gzBytes: compressed.byteLength,
    nameEn: model.nameEn,
    installedAt: Date.now(),
    source: 'local-file',
    sourceLabel: 'local file',
  };
  await putModel(meta, raw);
  return { meta, sourceLabel: 'local file' };
}

/** True when the compressed preview copy of this model exists in the app bundle (checked once at runtime). */
const bundledCache = new Map<string, boolean>();
export async function hasBundledCopy(model: CatalogModel): Promise<boolean> {
  if (!BUNDLED_PREVIEW_MODELS.includes(model.id)) return false;
  const hit = bundledCache.get(model.id);
  if (hit !== undefined) return hit;
  try {
    const res = await fetch(`/models/${model.gzFile}`, { method: 'HEAD' });
    const ok = res.ok;
    bundledCache.set(model.id, ok);
    return ok;
  } catch {
    return false;
  }
}
