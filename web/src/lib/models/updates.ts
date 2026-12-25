// Official language-pack updates from the authoritative upstream distribution.
//
// TinyASR publishes its models in the Hugging Face repository TelegramMessenger/TinyASR and has no semantic
// versions or release API. A "revision" here is therefore the Hugging Face repository commit SHA, and the identity of
// a pack is its Git LFS object: the SHA-256 and size of the upstream `.tzf.gz`. Downloads are verified against that
// LFS SHA-256, decompressed, checked for a TZF container version the bundled TinyASR runtime understands, and only
// then moved from staging into IndexedDB in an atomic swap that keeps the previous working copy for rollback.
//
// Nothing here runs automatically: a check contacts Hugging Face only when the user asks for it.

import { ASR_MODELS, UPSTREAM, modelById, type CatalogModel } from './catalog';
import { PINNED_UPSTREAM } from './pinned-upstream';
import {
  activateStagedModel,
  assertSpaceForUpdate,
  clearStagedModel,
  getModelMeta,
  getStagedModel,
  patchModelMeta,
  putStagedModel,
  rollbackModel,
  type InstallProgress,
  type ModelMeta,
} from './store';
import { gunzipBuf } from '../engine/client';
import { asrService } from '../asr/service';
import { batchController } from '../asr/batch';
import { liveController } from '../asr/live';
import { sha256Hex } from '../util';

/** Highest TZF model container version the bundled TinyASR runtime (API 10) reads: TZF1 … TZF7. */
export const MAX_TZF_VERSION = 7;

/** Cache key for the last successful update check (localStorage). */
export const UPDATE_CACHE_KEY = 'goftar.modelUpdates.v1';

/** Hugging Face API endpoint of the authoritative model repository. */
export const UPSTREAM_API = `https://huggingface.co/api/models/${UPSTREAM.hfRepo}`;

/** Direct download endpoint for a pack at a given revision. */
export function upstreamDownloadUrl(revision: string, file: string): string {
  return `https://huggingface.co/${UPSTREAM.hfRepo}/resolve/${encodeURIComponent(revision)}/models/${encodeURIComponent(file)}`;
}

export interface UpstreamRelease {
  /** Hugging Face repository commit SHA, 40 hex characters */
  revision: string;
  /** Repository HEAD modification time reported by Hugging Face, when present */
  lastModified: string | null;
  /** Title of the latest commit on main, when the commits endpoint could be read */
  commitTitle: string | null;
  commitDate: string | null;
}

export interface UpstreamPack {
  id: string;
  file: string;
  /** SHA-256 of the upstream compressed `.tzf.gz` (Git LFS oid) */
  gzSha256: string;
  gzBytes: number;
}

export interface UpdateCache {
  /** Time of the last successful check (ms since epoch) */
  checkedAt: number;
  release: UpstreamRelease;
  packs: Record<string, UpstreamPack>;
}

const SHA1_RE = /^[0-9a-f]{40}$/;
const SHA256_RE = /^[0-9a-f]{64}$/;

function catalogIdForFile(file: string): string | null {
  if (!file.endsWith('.tzf.gz')) return null;
  const id = file.slice(0, -'.tzf.gz'.length);
  return modelById(id) ? id : null;
}

/** Parse the Hugging Face model info response into the authoritative release identity. */
export function parseUpstreamModelInfo(data: unknown): UpstreamRelease {
  if (!data || typeof data !== 'object') throw new Error('Unexpected response from Hugging Face.');
  const obj = data as Record<string, unknown>;
  if (typeof obj.sha !== 'string' || !SHA1_RE.test(obj.sha)) throw new Error('Hugging Face did not report a valid repository revision.');
  return {
    revision: obj.sha,
    lastModified: typeof obj.lastModified === 'string' ? obj.lastModified : null,
    commitTitle: null,
    commitDate: null,
  };
}

/** Parse the Hugging Face tree listing into per-pack compressed identity, keeping catalog models only. */
export function parseUpstreamTree(data: unknown): Record<string, UpstreamPack> {
  if (!Array.isArray(data)) throw new Error('Unexpected model list from Hugging Face.');
  const packs: Record<string, UpstreamPack> = {};
  for (const raw of data) {
    if (!raw || typeof raw !== 'object') continue;
    const entry = raw as Record<string, unknown>;
    if (entry.type !== 'file' || typeof entry.path !== 'string') continue;
    const file = entry.path.split('/').pop() ?? '';
    if (entry.path !== `models/${file}`) continue;
    const id = catalogIdForFile(file);
    if (!id) continue;
    const lfs = entry.lfs as Record<string, unknown> | undefined;
    const gzSha256 = lfs && typeof lfs.oid === 'string' ? lfs.oid : null;
    const size = typeof entry.size === 'number' && Number.isFinite(entry.size) ? entry.size : null;
    // Every pack must carry a verifiable LFS SHA-256 and size; entries without one are ignored rather than trusted.
    if (!gzSha256 || !SHA256_RE.test(gzSha256) || !size || size <= 0) continue;
    packs[id] = { id, file, gzSha256, gzBytes: size };
  }
  return packs;
}

export function parseUpstreamCommit(data: unknown): { title: string; date: string } | null {
  if (!Array.isArray(data) || !data.length) return null;
  const first = data[0] as Record<string, unknown> | undefined;
  if (!first || typeof first.title !== 'string') return null;
  return { title: first.title, date: typeof first.date === 'string' ? first.date : '' };
}

/** Load the last successful check from localStorage (null when absent or malformed). */
export function loadUpdateCache(): UpdateCache | null {
  try {
    const raw = localStorage.getItem(UPDATE_CACHE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<UpdateCache>;
    if (!parsed || typeof parsed.checkedAt !== 'number' || !parsed.release || !SHA1_RE.test(String(parsed.release.revision))) return null;
    return {
      checkedAt: parsed.checkedAt,
      release: {
        revision: String(parsed.release.revision),
        lastModified: typeof parsed.release.lastModified === 'string' ? parsed.release.lastModified : null,
        commitTitle: typeof parsed.release.commitTitle === 'string' ? parsed.release.commitTitle : null,
        commitDate: typeof parsed.release.commitDate === 'string' ? parsed.release.commitDate : null,
      },
      packs: parsed.packs && typeof parsed.packs === 'object' ? (parsed.packs as Record<string, UpstreamPack>) : {},
    };
  } catch {
    return null;
  }
}

export function saveUpdateCache(cache: UpdateCache): void {
  try {
    localStorage.setItem(UPDATE_CACHE_KEY, JSON.stringify(cache));
  } catch {
    /* storage can be unavailable or full; the in-memory result still works */
  }
}

async function fetchJson(url: string, fetchImpl: typeof fetch, signal?: AbortSignal, timeoutMs = 25_000): Promise<unknown> {
  const ctrl = new AbortController();
  const onAbort = () => ctrl.abort();
  if (signal) {
    if (signal.aborted) throw new DOMException('Update check cancelled', 'AbortError');
    signal.addEventListener('abort', onAbort, { once: true });
  }
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    let res: Response;
    try {
      res = await fetchImpl(url, { signal: ctrl.signal, cache: 'no-store', headers: { Accept: 'application/json' } });
    } catch (err) {
      if (signal?.aborted) throw new DOMException('Update check cancelled', 'AbortError');
      throw new Error('Could not reach Hugging Face. Check your connection and try again.');
    }
    if (!res.ok) throw new Error(`Hugging Face returned HTTP ${res.status}.`);
    try {
      return await res.json();
    } catch {
      throw new Error('Hugging Face returned an unreadable response.');
    }
  } finally {
    clearTimeout(timer);
    signal?.removeEventListener('abort', onAbort);
  }
}

export interface CheckUpdateOptions {
  fetchImpl?: typeof fetch;
  signal?: AbortSignal;
  now?: () => number;
  timeoutMs?: number;
}

/**
 * Ask the authoritative Hugging Face repository for its current revision and the content identity of every language
 * pack. The result is cached with its timestamp so installed models can be compared while offline.
 */
export async function checkForModelUpdates(opts: CheckUpdateOptions = {}): Promise<UpdateCache> {
  const fetchImpl = opts.fetchImpl ?? fetch;
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    throw new Error('You are offline. Connect to the internet to check for updates.');
  }
  const info = await fetchJson(UPSTREAM_API, fetchImpl, opts.signal, opts.timeoutMs);
  const release = parseUpstreamModelInfo(info);
  const tree = await fetchJson(`${UPSTREAM_API}/tree/${release.revision}/models`, fetchImpl, opts.signal, opts.timeoutMs);
  const packs = parseUpstreamTree(tree);
  if (!Object.keys(packs).length) throw new Error('Hugging Face did not list any TinyASR language packs.');
  // Release notes: the latest commit title is helpful context but not required for the check to succeed.
  try {
    const commits = await fetchJson(`${UPSTREAM_API}/commits/main?limit=1`, fetchImpl, opts.signal, Math.min(opts.timeoutMs ?? 25_000, 10_000));
    const commit = parseUpstreamCommit(commits);
    if (commit) {
      release.commitTitle = commit.title;
      release.commitDate = commit.date;
    }
  } catch (err) {
    if (err instanceof DOMException && err.name === 'AbortError' && opts.signal?.aborted) throw err;
    /* commits are optional release information */
  }
  const cache: UpdateCache = { checkedAt: (opts.now ?? Date.now)(), release, packs };
  saveUpdateCache(cache);
  return cache;
}

/** Read the TZF container version from the first bytes of an uncompressed model, or null when it is not TinyASR. */
export function parseTzfVersion(bytes: Uint8Array): number | null {
  if (bytes.length < 4) return null;
  if (bytes[0] !== 0x54 || bytes[1] !== 0x5a || bytes[2] !== 0x46) return null; // "TZF"
  const d = bytes[3] - 0x30;
  return d >= 1 && d <= 9 ? d : null;
}

export type ModelUpdateState = 'up-to-date' | 'update-available' | 'requires-app-update' | 'local' | 'unknown';

export interface ModelUpdateStatus {
  modelId: string;
  state: ModelUpdateState;
  installedRevision: string | null;
  installedSha256: string;
  installedGzSha256: string | null;
  latestRevision: string | null;
  latestGzSha256: string | null;
  latestGzBytes: number | null;
  /** TZF version that needs a newer app, when known */
  requiredTzfVersion: number | null;
}

function installedPinnedGz(model: CatalogModel, meta: ModelMeta): string | null {
  if (meta.upstreamGzSha256) return meta.upstreamGzSha256;
  if (meta.sha256 === model.sha256) return PINNED_UPSTREAM[model.id]?.gzSha256 ?? null;
  return null;
}

/**
 * Compare an installed model's content identity with the latest upstream pack. Filenames and compressed sizes are
 * never used alone: the upstream Git LFS SHA-256 of the compressed pack is compared with the identity recorded for
 * the installed copy (or, for packs installed from the original catalog pin, with the pinned upstream identity).
 */
export function evaluateModelUpdate(model: CatalogModel, meta: ModelMeta, cache: UpdateCache | null): ModelUpdateStatus {
  const latest = cache?.packs[model.id] ?? null;
  const installedGz = installedPinnedGz(model, meta);
  const installedRevision = meta.upstreamRevision ?? (meta.sha256 === model.sha256 ? UPSTREAM.hfRevision : null);
  if (!latest || !cache) {
    return {
      modelId: model.id,
      state: 'local',
      installedRevision,
      installedSha256: meta.sha256,
      installedGzSha256: installedGz,
      latestRevision: null,
      latestGzSha256: null,
      latestGzBytes: null,
      requiredTzfVersion: null,
    };
  }
  let state: ModelUpdateState;
  if (meta.incompatible && meta.incompatible.gzSha256 === latest.gzSha256) {
    state = 'requires-app-update';
  } else if (installedGz === latest.gzSha256) {
    state = 'up-to-date';
  } else {
    state = 'update-available';
  }
  return {
    modelId: model.id,
    state,
    installedRevision,
    installedSha256: meta.sha256,
    installedGzSha256: installedGz,
    latestRevision: cache.release.revision,
    latestGzSha256: latest.gzSha256,
    latestGzBytes: latest.gzBytes,
    requiredTzfVersion: state === 'requires-app-update' ? (meta.incompatible?.tzfVersion ?? null) : null,
  };
}

const BUSY_LIVE_STATES: ReadonlySet<string> = new Set(['starting', 'listening', 'paused', 'stopping', 'refining']);

/** Pure check used by the Models page and by update requests: an active recording or queued/running file job. */
export function isTranscriptionActive(liveStatus: string, jobs: ReadonlyArray<{ status: string }>): boolean {
  if (BUSY_LIVE_STATES.has(liveStatus)) return true;
  return jobs.some((j) => j.status === 'running' || j.status === 'queued');
}

/** True while a live recording or a queued/running file job is using the engine and models. */
export async function isTranscriptionBusy(): Promise<boolean> {
  return isTranscriptionActive(liveController.getState().status, batchController.getJobs());
}

export type UpdateOutcome =
  | { outcome: 'updated'; meta: ModelMeta; previousMeta: ModelMeta; tzfVersion: number }
  | { outcome: 'unchanged'; meta: ModelMeta; tzfVersion: number }
  | { outcome: 'requires-app-update'; tzfVersion: number; meta: ModelMeta | null };

export interface UpdateOptions {
  fetchImpl?: typeof fetch;
  signal?: AbortSignal;
  onProgress?: (p: InstallProgress) => void;
  now?: () => number;
  /** Injectable hooks (tests / callers); defaults check the controllers and unload the model from the engine. */
  isBusy?: () => boolean | Promise<boolean>;
  assertSpace?: (incomingBytes: number) => Promise<void>;
  beforeActivate?: (modelId: string) => Promise<void>;
}

const UPDATE_SOURCE_LABEL = `Hugging Face (${UPSTREAM.hfRepo})`;

function abortError(): DOMException {
  return new DOMException('Download cancelled', 'AbortError');
}

async function downloadPack(
  url: string,
  expectedBytes: number,
  fetchImpl: typeof fetch,
  onProgress: (loaded: number, total: number) => void,
  signal?: AbortSignal,
): Promise<ArrayBuffer> {
  let res: Response;
  try {
    res = await fetchImpl(url, { signal, cache: 'no-store' });
  } catch (err) {
    if (signal?.aborted) throw abortError();
    throw new Error('Could not reach Hugging Face. Check your connection and try again.');
  }
  if (!res.ok) {
    if (res.status === 404) throw new Error('This revision is no longer available on Hugging Face. Check for updates again.');
    throw new Error(`Hugging Face returned HTTP ${res.status}.`);
  }
  const total = expectedBytes;
  onProgress(0, total);
  if (!res.body) {
    const buf = await res.arrayBuffer();
    onProgress(buf.byteLength, total);
    return buf;
  }
  const reader = res.body.getReader();
  const parts: Uint8Array[] = [];
  let loaded = 0;
  let lastEmit = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      loaded += value.byteLength;
      if (loaded > total) {
        try {
          await reader.cancel();
        } catch {
          /* ignore */
        }
        throw new Error('The downloaded file is larger than the upstream manifest says. The installed model was kept.');
      }
      parts.push(value);
      const now = typeof performance !== 'undefined' ? performance.now() : Date.now();
      if (now - lastEmit > 80) {
        lastEmit = now;
        onProgress(loaded, total);
      }
    }
  } catch (err) {
    if (signal?.aborted) throw abortError();
    if (err instanceof Error && /larger than the upstream manifest/.test(err.message)) throw err;
    throw new Error('The download was interrupted. The installed model was kept; check your connection and try again.');
  }
  onProgress(loaded, total);
  if (loaded !== total) {
    throw new Error(`The download was interrupted (received ${loaded} of ${total} bytes). The installed model was kept.`);
  }
  const out = new Uint8Array(loaded);
  let off = 0;
  for (const p of parts) {
    out.set(p, off);
    off += p.byteLength;
  }
  return out.buffer;
}

/**
 * Download, verify and atomically install the upstream revision of a catalog model described by `cache`.
 * The installed copy is left untouched on any failure before the final atomic swap; the previous working copy is
 * kept as a backup for rollback.
 */
export async function installModelUpdate(model: CatalogModel, cache: UpdateCache, opts: UpdateOptions = {}): Promise<UpdateOutcome> {
  const signal = opts.signal;
  const now = opts.now ?? Date.now;
  const fetchImpl = opts.fetchImpl ?? fetch;
  const pack = cache.packs[model.id];
  if (!pack) throw new Error('This model is not published in the upstream catalog.');
  if (!SHA1_RE.test(cache.release.revision)) throw new Error('The cached update information is invalid. Check for updates again.');

  const busy = opts.isBusy ? await opts.isBusy() : await isTranscriptionBusy();
  if (busy) throw new Error('An active transcription is using the models. Stop it before updating.');
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    throw new Error('You are offline. Connect to the internet to download updates.');
  }
  if (signal?.aborted) throw abortError();

  const installed = await getModelMeta(model.id);
  if (!installed) throw new Error('This model is not installed.');

  const assertSpace = opts.assertSpace ?? assertSpaceForUpdate;
  await assertSpace(installed.rawBytes);

  const base = { modelId: model.id, sourceLabel: UPDATE_SOURCE_LABEL, attempt: 1 };
  const emit = (phase: InstallProgress['phase'], loaded: number, total: number) => opts.onProgress?.({ ...base, phase, loaded, total });

  const url = upstreamDownloadUrl(cache.release.revision, pack.file);
  emit('download', 0, pack.gzBytes);
  const compressed = await downloadPack(url, pack.gzBytes, fetchImpl, (loaded, total) => emit('download', loaded, total), signal);
  if (signal?.aborted) throw abortError();

  // 1. Trustworthy upstream checksum: SHA-256 of the compressed pack as published in the Hugging Face tree (LFS).
  emit('verify', 0, pack.gzBytes);
  const gzHash = await sha256Hex(compressed);
  if (gzHash !== pack.gzSha256) {
    throw new Error('Integrity check failed: the downloaded update does not match the SHA-256 in the upstream manifest. The installed model was kept.');
  }

  // 2. Unpack, check the container version against the bundled runtime, and hash the uncompressed bytes.
  let raw: ArrayBuffer;
  try {
    raw = await gunzipBuf(compressed);
  } catch {
    throw new Error('The downloaded update is not valid gzip data. The installed model was kept.');
  }
  const tzfVersion = parseTzfVersion(new Uint8Array(raw, 0, Math.min(16, raw.byteLength)));
  if (tzfVersion === null) {
    throw new Error('The downloaded update is not a valid TinyASR model file. The installed model was kept.');
  }
  if (tzfVersion > MAX_TZF_VERSION) {
    const patched = await patchModelMeta(model.id, {
      incompatible: { gzSha256: pack.gzSha256, tzfVersion, revision: cache.release.revision },
    }).catch(() => null);
    return { outcome: 'requires-app-update', tzfVersion, meta: patched };
  }
  const rawSha256 = await sha256Hex(raw);
  if (signal?.aborted) throw abortError();

  // 3. Same uncompressed content as the installed copy (upstream repackaged it): record the new identity, keep bytes.
  if (rawSha256 === installed.sha256 && raw.byteLength === installed.rawBytes) {
    const patched = await patchModelMeta(model.id, {
      upstreamRevision: cache.release.revision,
      upstreamGzSha256: pack.gzSha256,
      upstreamGzBytes: pack.gzBytes,
      tzfVersion,
      incompatible: null,
    });
    const meta = patched ?? { ...installed, upstreamRevision: cache.release.revision, upstreamGzSha256: pack.gzSha256, upstreamGzBytes: pack.gzBytes, tzfVersion };
    emit('done', installed.rawBytes, installed.rawBytes);
    return { outcome: 'unchanged', meta, tzfVersion };
  }

  // 4. Stage the validated bytes in temporary storage and re-verify them before activation.
  emit('store', 0, raw.byteLength);
  try {
    await putStagedModel(model.id, raw);
    const staged = await getStagedModel(model.id);
    if (!staged || staged.byteLength !== raw.byteLength || (await sha256Hex(staged)) !== rawSha256) {
      throw new Error('The staged update could not be written correctly. The installed model was kept.');
    }
    if (signal?.aborted) throw abortError();
    const beforeActivate = opts.beforeActivate ?? ((id: string) => asrService.unloadModel(id));
    await beforeActivate(model.id);
    if (signal?.aborted) throw abortError();
    const nextMeta: ModelMeta = {
      id: model.id,
      file: model.file,
      sha256: rawSha256,
      rawBytes: raw.byteLength,
      gzBytes: compressed.byteLength,
      nameEn: model.nameEn,
      installedAt: installed.installedAt,
      source: url,
      sourceLabel: UPDATE_SOURCE_LABEL,
      upstreamRevision: cache.release.revision,
      upstreamGzSha256: pack.gzSha256,
      upstreamGzBytes: pack.gzBytes,
      tzfVersion,
      updatedAt: now(),
      incompatible: null,
    };
    emit('store', raw.byteLength, raw.byteLength);
    await activateStagedModel(model.id, nextMeta, raw);
    emit('done', raw.byteLength, raw.byteLength);
    return { outcome: 'updated', meta: nextMeta, previousMeta: installed, tzfVersion };
  } catch (err) {
    await clearStagedModel(model.id).catch(() => undefined);
    if (err instanceof DOMException && err.name === 'AbortError') throw err;
    const msg = err instanceof Error ? err.message : String(err);
    if (/Not enough browser storage/.test(msg) || /installed model was kept/.test(msg)) throw err;
    throw new Error(`Could not activate the update. The installed model was kept. ${msg}`);
  }
}

/** Restore the previous working version of an updated model and unload the current one from the engine. */
export async function restorePreviousModel(modelId: string): Promise<ModelMeta> {
  try {
    await asrService.unloadModel(modelId);
  } catch {
    /* engine may not be running */
  }
  return rollbackModel(modelId);
}

/** Models in the catalog in a stable order (used by the update summary). */
export function catalogModelIds(): string[] {
  return ASR_MODELS.map((m) => m.id);
}
