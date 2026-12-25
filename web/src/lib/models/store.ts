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
  /** Hugging Face repo commit the installed content is known to match (when known). */
  upstreamRevision?: string;
  /** SHA-256 of the upstream `.tzf.gz` (Hugging Face LFS oid) the content was verified against, when known. */
  upstreamGzSha256?: string;
  /** Size in bytes of that upstream `.tzf.gz`. */
  upstreamGzBytes?: number;
  /** TZF container version detected in the uncompressed model bytes. */
  tzfVersion?: number;
  /** Last successful in-place update, when any. */
  updatedAt?: number;
  /** Upstream revision found incompatible with the bundled runtime (requires a newer app). */
  incompatible?: { gzSha256: string; tzfVersion: number; revision: string } | null;
}

const STAGE_PREFIX = '__staging__:';
const BACKUP_PREFIX = '__backup__:';
const isInternalKey = (id: string): boolean => id.startsWith(STAGE_PREFIX) || id.startsWith(BACKUP_PREFIX);
const stageKey = (id: string): string => STAGE_PREFIX + id;
const backupKey = (id: string): string => BACKUP_PREFIX + id;

interface BackupMetaRecord {
  id: string;
  meta: ModelMeta;
  backedUpAt: number;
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
  const rows = (await idbReq(tx.objectStore(META_STORE).getAll())) as Array<ModelMeta | BackupMetaRecord>;
  return rows.filter((r): r is ModelMeta => !isInternalKey(r.id));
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
    if (isQuotaError(err)) {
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
  tx.objectStore(META_STORE).delete(backupKey(id));
  tx.objectStore(BLOB_STORE).delete(backupKey(id));
  tx.objectStore(BLOB_STORE).delete(stageKey(id));
  await txDone(tx);
  emitChanged();
}

/** Patch a single installed model's metadata without touching its stored bytes. */
export async function patchModelMeta(id: string, patch: Partial<ModelMeta>): Promise<ModelMeta | null> {
  const db = await openDb();
  const tx = db.transaction(META_STORE, 'readwrite');
  const store = tx.objectStore(META_STORE);
  const cur = (await idbReq(store.get(id))) as ModelMeta | undefined;
  if (!cur) {
    tx.abort();
    return null;
  }
  const next: ModelMeta = { ...cur, ...patch, id: cur.id };
  store.put(next);
  await txDone(tx);
  emitChanged();
  return next;
}

// ---- Staged updates, atomic activation and rollback ------------------------------------------------------------
// Updates are written to a reserved staging key first. Activation swaps meta + bytes in one IndexedDB transaction
// while copying the previous working record to a reserved backup key, so a failed or interrupted update leaves the
// installed model intact and a bad activation can be rolled back.

/** Write validated update bytes to temporary (staging) storage. */
const UPDATE_QUOTA_MESSAGE =
  'Not enough browser storage for this model update. The installed model was kept. Free some space in Projects, or clear unused models in Models.';

function isQuotaError(err: unknown): boolean {
  return err instanceof DOMException && (err.name === 'QuotaExceededError' || err.name === 'NS_ERROR_DOM_QUOTA_REACHED');
}

export async function putStagedModel(id: string, data: ArrayBuffer): Promise<void> {
  const db = await openDb();
  const tx = db.transaction(BLOB_STORE, 'readwrite');
  tx.objectStore(BLOB_STORE).put({ id: stageKey(id), data });
  try {
    await txDone(tx);
  } catch (err) {
    if (isQuotaError(err)) throw new Error(UPDATE_QUOTA_MESSAGE);
    throw err;
  }
}

export async function getStagedModel(id: string): Promise<ArrayBuffer | null> {
  const db = await openDb();
  const tx = db.transaction(BLOB_STORE, 'readonly');
  const rec = (await idbReq(tx.objectStore(BLOB_STORE).get(stageKey(id)))) as { id: string; data: ArrayBuffer } | undefined;
  return rec?.data ?? null;
}

export async function clearStagedModel(id: string): Promise<void> {
  const db = await openDb();
  const tx = db.transaction(BLOB_STORE, 'readwrite');
  tx.objectStore(BLOB_STORE).delete(stageKey(id));
  await txDone(tx);
}

/** Atomically replace an installed model with validated staged bytes, keeping the previous version as a backup. */
export async function activateStagedModel(id: string, nextMeta: ModelMeta, nextData: ArrayBuffer): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([META_STORE, BLOB_STORE], 'readwrite');
  const metas = tx.objectStore(META_STORE);
  const blobs = tx.objectStore(BLOB_STORE);
  try {
    const oldMeta = (await idbReq(metas.get(id))) as ModelMeta | undefined;
    const oldBlob = (await idbReq(blobs.get(id))) as { id: string; data: ArrayBuffer } | undefined;
    if (oldMeta && oldBlob) {
      metas.put({ id: backupKey(id), meta: oldMeta, backedUpAt: Date.now() } satisfies BackupMetaRecord);
      blobs.put({ id: backupKey(id), data: oldBlob.data });
    }
    metas.put({ ...nextMeta, id });
    blobs.put({ id, data: nextData });
    blobs.delete(stageKey(id));
    await txDone(tx);
  } catch (err) {
    try {
      tx.abort();
    } catch {
      /* already aborted */
    }
    if (isQuotaError(err)) throw new Error(UPDATE_QUOTA_MESSAGE);
    throw err;
  }
  emitChanged();
}

interface BackupBlobRecord {
  id: string;
  data: ArrayBuffer;
}

/** Metadata of the previous working version kept for rollback, or null. */
export async function getBackupMeta(id: string): Promise<ModelMeta | null> {
  const db = await openDb();
  const tx = db.transaction(META_STORE, 'readonly');
  const rec = (await idbReq(tx.objectStore(META_STORE).get(backupKey(id)))) as BackupMetaRecord | undefined;
  return rec?.meta ?? null;
}

/** All models that currently have a previous version stored for rollback. */
export async function listBackupMetas(): Promise<ModelMeta[]> {
  const db = await openDb();
  const tx = db.transaction(META_STORE, 'readonly');
  const rows = (await idbReq(tx.objectStore(META_STORE).getAll())) as Array<ModelMeta | BackupMetaRecord>;
  return rows.filter((r): r is BackupMetaRecord => r.id.startsWith(BACKUP_PREFIX)).map((r) => r.meta);
}

/** Restore the previous working version of a model (rollback) and remove the backup. */
export async function rollbackModel(id: string): Promise<ModelMeta> {
  const db = await openDb();
  const tx = db.transaction([META_STORE, BLOB_STORE], 'readwrite');
  const metas = tx.objectStore(META_STORE);
  const blobs = tx.objectStore(BLOB_STORE);
  const rec = (await idbReq(metas.get(backupKey(id)))) as BackupMetaRecord | undefined;
  const blob = (await idbReq(blobs.get(backupKey(id)))) as BackupBlobRecord | undefined;
  if (!rec || !blob) {
    tx.abort();
    throw new Error('No previous version is stored for this model.');
  }
  metas.put({ ...rec.meta, id });
  blobs.put({ id, data: blob.data });
  metas.delete(backupKey(id));
  blobs.delete(backupKey(id));
  await txDone(tx);
  emitChanged();
  return rec.meta;
}

/** Remove the stored backup copy (the current version is kept as the working model). */
export async function discardBackup(id: string): Promise<void> {
  const db = await openDb();
  const tx = db.transaction([META_STORE, BLOB_STORE], 'readwrite');
  const had = (await idbReq(tx.objectStore(META_STORE).get(backupKey(id)))) !== undefined;
  tx.objectStore(META_STORE).delete(backupKey(id));
  tx.objectStore(BLOB_STORE).delete(backupKey(id));
  await txDone(tx);
  if (had) emitChanged();
}

export type VerifyState = 'ok' | 'removed' | 'restored' | 'missing';

/**
 * Verify stored bytes against the checksum recorded at install/update time (the catalog pin for pinned packs, the
 * verified upstream hash for updated packs). A corrupt pack is removed; when a previous working version exists it is
 * restored instead.
 */
export async function verifyInstalledModelState(model: CatalogModel): Promise<VerifyState> {
  const meta = await getModelMeta(model.id);
  const data = await getModelData(model.id);
  if (!meta || !data) return 'missing';
  const expectedBytes = meta.rawBytes;
  const expectedSha = meta.sha256;
  let ok = data.byteLength === expectedBytes;
  if (ok) ok = (await sha256Hex(data)) === expectedSha;
  if (ok) return 'ok';
  const backup = await getBackupMeta(model.id);
  if (backup) {
    await rollbackModel(model.id);
    return 'restored';
  }
  await deleteModel(model.id);
  return 'removed';
}

/** Verify stored bytes against the recorded checksum; remove the record and return false when corrupted. */
export async function verifyInstalledModel(model: CatalogModel): Promise<boolean> {
  const state = await verifyInstalledModelState(model);
  return state === 'ok' || state === 'restored';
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

async function assertSpace(factor: number, incomingBytes: number): Promise<void> {
  const est = await estimateStorage();
  if (!est.supported || !est.quota) return;
  const free = est.quota - est.usage;
  const need = Math.ceil(incomingBytes * factor);
  if (free < need) {
    throw new Error(
      `Not enough storage: about ${(need / 1e6).toFixed(0)} MB is needed but only ${(Math.max(0, free) / 1e6).toFixed(0)} MB is free. ` +
        'Delete unused models or projects, or free disk space, then try again.',
    );
  }
}

/** Throw a friendly error when the estimated free space is not enough for a download of `incomingBytes`. */
export async function assertSpaceFor(incomingBytes: number): Promise<void> {
  // Budget: compressed download (~gzBytes) plus uncompressed storage; conservative 1.25x of uncompressed.
  await assertSpace(1.25, incomingBytes);
}

/**
 * Space needed before staging an update: the staged uncompressed pack and the backup of the previous working copy
 * both exist at peak (the previous copy is already counted in current usage), so ask for 2.5x the pack size.
 */
export async function assertSpaceForUpdate(incomingBytes: number): Promise<void> {
  await assertSpace(2.5, incomingBytes);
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
        upstreamRevision: UPSTREAM.hfRevision,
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
    upstreamRevision: UPSTREAM.hfRevision,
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
