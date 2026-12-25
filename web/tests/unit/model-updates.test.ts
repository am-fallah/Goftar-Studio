// Unit tests: official model updates against a deterministic SIMULATED upstream (no network).
// Real Hugging Face connectivity is covered separately in upstream-live.test.ts (opt-in, clearly labelled).

import 'fake-indexeddb/auto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { gzipSync } from 'node:zlib';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { modelById, UPSTREAM, type CatalogModel } from '../../src/lib/models/catalog';
import { PINNED_UPSTREAM, PINNED_UPSTREAM_REVISION } from '../../src/lib/models/pinned-upstream';
import {
  activateStagedModel,
  deleteModel,
  discardBackup,
  getBackupMeta,
  getModelData,
  getModelMeta,
  getStagedModel,
  installModel,
  listBackupMetas,
  listInstalledModels,
  patchModelMeta,
  putModel,
  putStagedModel,
  rollbackModel,
  verifyInstalledModelState,
  assertSpaceForUpdate,
  type ModelMeta,
} from '../../src/lib/models/store';
import {
  MAX_TZF_VERSION,
  UPDATE_CACHE_KEY,
  checkForModelUpdates,
  evaluateModelUpdate,
  installModelUpdate,
  isTranscriptionActive,
  loadUpdateCache,
  parseTzfVersion,
  parseUpstreamCommit,
  parseUpstreamModelInfo,
  parseUpstreamTree,
  restorePreviousModel,
  upstreamDownloadUrl,
  type UpdateCache,
} from '../../src/lib/models/updates';
import { sha256Hex } from '../../src/lib/util';
import { DEFAULT_SETTINGS } from '../../src/lib/types';

// ---- test environment helpers --------------------------------------------------------------------------------------

class MemoryStorage {
  private map = new Map<string, string>();
  getItem(k: string): string | null {
    return this.map.has(k) ? this.map.get(k)! : null;
  }
  setItem(k: string, v: string): void {
    this.map.set(k, String(v));
  }
  removeItem(k: string): void {
    this.map.delete(k);
  }
  clear(): void {
    this.map.clear();
  }
  key(i: number): string | null {
    return [...this.map.keys()][i] ?? null;
  }
  get length(): number {
    return this.map.size;
  }
}

const storage = new MemoryStorage();
vi.stubGlobal('localStorage', storage);

const MODEL = modelById('fa') as CatalogModel;
const OLD_REV = '1111111111111111111111111111111111111111';
const NEW_REV = '2222222222222222222222222222222222222222';
const THIRD_REV = '3333333333333333333333333333333333333333';
const OLD_GZ_SHA = 'a'.repeat(64);
const FA_FILE = 'fa.tzf.gz';

function makeRaw(magic: string, fill: number, size = 96): Uint8Array {
  const out = new Uint8Array(size);
  out.set([...magic].map((c) => c.charCodeAt(0)), 0);
  for (let i = magic.length; i < size; i++) out[i] = (fill + i * 7) & 0xff;
  return out;
}

function gz(raw: Uint8Array, level: 1 | 9 = 9): Uint8Array {
  return new Uint8Array(gzipSync(raw, { level }));
}

function ab(bytes: Uint8Array): ArrayBuffer {
  return bytes.slice().buffer;
}

async function seedOld(raw: Uint8Array, patch: Partial<ModelMeta> = {}): Promise<ModelMeta> {
  const sha = await sha256Hex(ab(raw));
  const meta: ModelMeta = {
    id: MODEL.id,
    file: MODEL.file,
    sha256: sha,
    rawBytes: raw.byteLength,
    gzBytes: 123,
    nameEn: MODEL.nameEn,
    installedAt: 1000,
    source: 'test',
    sourceLabel: 'test install',
    upstreamRevision: OLD_REV,
    upstreamGzSha256: OLD_GZ_SHA,
    tzfVersion: 7,
    ...patch,
  };
  await putModel(meta, ab(raw));
  return meta;
}

async function cacheFor(raw: Uint8Array, revision = NEW_REV, opts: { level?: 1 | 9; gzBytesOverride?: number } = {}): Promise<UpdateCache> {
  const gzBytes = gz(raw, opts.level ?? 9);
  const gzSha256 = await sha256Hex(ab(gzBytes));
  return {
    checkedAt: 1_700_000_000_000,
    release: { revision, lastModified: '2026-12-24T10:00:00.000Z', commitTitle: 'Update Persian pack', commitDate: '2026-12-24T09:00:00.000Z' },
    packs: {
      [MODEL.id]: { id: MODEL.id, file: FA_FILE, gzSha256, gzBytes: opts.gzBytesOverride ?? gzBytes.byteLength },
    },
  };
}

interface FetchPlan {
  info?: unknown;
  tree?: unknown;
  commits?: unknown;
  infoStatus?: number;
  treeStatus?: number;
  json?: Record<string, unknown>;
}

/** Minimal fetch double for the update checker. Records every requested URL. */
function mockCheckFetch(plan: FetchPlan): { fetchImpl: typeof fetch; calls: string[] } {
  const calls: string[] = [];
  const fetchImpl = (async (input: RequestInfo | URL) => {
    const url = String(input);
    calls.push(url);
    if (url === `https://huggingface.co/api/models/${UPSTREAM.hfRepo}`) {
      if (plan.infoStatus && plan.infoStatus !== 200) return new Response('nope', { status: plan.infoStatus });
      return new Response(JSON.stringify(plan.info ?? { sha: NEW_REV, lastModified: '2026-12-24T10:00:00.000Z' }), { status: 200 });
    }
    if (url === `https://huggingface.co/api/models/${UPSTREAM.hfRepo}/tree/${(plan.info as { sha?: string } | undefined)?.sha ?? NEW_REV}/models`) {
      if (plan.treeStatus && plan.treeStatus !== 200) return new Response('nope', { status: plan.treeStatus });
      return new Response(JSON.stringify(plan.tree ?? []), { status: 200 });
    }
    if (url.startsWith(`https://huggingface.co/api/models/${UPSTREAM.hfRepo}/commits/main`)) {
      return new Response(JSON.stringify(plan.commits ?? []), { status: 200 });
    }
    return new Response('not found', { status: 404 });
  }) as typeof fetch;
  return { fetchImpl, calls };
}

function dlFetch(gzBytes: Uint8Array, calls: string[] = []): typeof fetch {
  return (async (input: RequestInfo | URL) => {
    calls.push(String(input));
    return new Response(ab(gzBytes), { status: 200, headers: { 'content-length': String(gzBytes.byteLength) } });
  }) as typeof fetch;
}

const hookIdle = { isBusy: () => false, assertSpace: async () => undefined, beforeActivate: async () => undefined };

beforeEach(async () => {
  storage.clear();
  await deleteModel(MODEL.id);
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.stubGlobal('localStorage', storage);
});

// ---- parsing and checking ------------------------------------------------------------------------------------------

describe('parseUpstreamModelInfo / parseUpstreamTree / parseUpstreamCommit', () => {
  it('reads the repository revision from the Hugging Face model info response', () => {
    const info = parseUpstreamModelInfo({ sha: NEW_REV, lastModified: '2026-12-24T10:00:00.000Z' });
    expect(info.revision).toBe(NEW_REV);
    expect(info.lastModified).toBe('2026-12-24T10:00:00.000Z');
    expect(() => parseUpstreamModelInfo(null)).toThrow(/Unexpected response/);
    expect(() => parseUpstreamModelInfo({ sha: 'not-a-sha' })).toThrow(/valid repository revision/);
    expect(() => parseUpstreamModelInfo({ lastModified: 'x' })).toThrow(/valid repository revision/);
  });

  it('keeps only catalog .tzf.gz packs that carry a 64-hex LFS SHA-256 and a positive size', () => {
    const oid = 'b'.repeat(64);
    const packs = parseUpstreamTree([
      { type: 'file', path: 'models/fa.tzf.gz', size: 1234, lfs: { oid, size: 1234 } },
      { type: 'file', path: 'models/en-ru-uk.tzf.gz', size: 2345, lfs: { oid: 'c'.repeat(64), size: 2345 } },
      // ignored: not a catalog model, wrong folder, directory, missing/invalid LFS, zero size
      { type: 'file', path: 'models/unknown-pack.tzf.gz', size: 10, lfs: { oid, size: 10 } },
      { type: 'file', path: 'checkpoints/float32/fa.tzf.gz', size: 10, lfs: { oid, size: 10 } },
      { type: 'directory', path: 'models/fa.tzf.gz' },
      { type: 'file', path: 'models/ar.tzf.gz', size: 99 },
      { type: 'file', path: 'models/ar.tzf.gz', size: 99, lfs: { oid: 'xyz', size: 99 } },
      { type: 'file', path: 'models/ar.tzf.gz', size: 0, lfs: { oid, size: 0 } },
      { type: 'file', path: 'models/tinylid.bin.gz', size: 10, lfs: { oid, size: 10 } },
      null,
      'nonsense',
    ]);
    expect(Object.keys(packs).sort()).toEqual(['en-ru-uk', 'fa']);
    expect(packs.fa).toEqual({ id: 'fa', file: 'fa.tzf.gz', gzSha256: oid, gzBytes: 1234 });
    expect(() => parseUpstreamTree({})).toThrow(/Unexpected model list/);
  });

  it('reads optional release notes from the latest commit and tolerates missing data', () => {
    expect(parseUpstreamCommit([{ title: 'Refresh Persian pack', date: '2026-12-24T09:00:00.000Z' }])).toEqual({
      title: 'Refresh Persian pack',
      date: '2026-12-24T09:00:00.000Z',
    });
    expect(parseUpstreamCommit([])).toBeNull();
    expect(parseUpstreamCommit([{ date: 'x' }])).toBeNull();
    expect(parseUpstreamCommit({})).toBeNull();
  });

  it('builds the pinned-revision download URL', () => {
    expect(upstreamDownloadUrl(NEW_REV, FA_FILE)).toBe(`https://huggingface.co/${UPSTREAM.hfRepo}/resolve/${NEW_REV}/models/fa.tzf.gz`);
  });

  it('the pinned upstream table matches the checked-in catalog pin', () => {
    expect(PINNED_UPSTREAM_REVISION).toBe(UPSTREAM.hfRevision);
    expect(Object.keys(PINNED_UPSTREAM)).toHaveLength(38);
    expect(PINNED_UPSTREAM.fa.gzSha256).toMatch(/^[0-9a-f]{64}$/);
    expect(PINNED_UPSTREAM['en-ru-uk'].gzSha256).toBe('5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53');
  });
});

describe('checkForModelUpdates (simulated Hugging Face responses)', () => {
  it('fetches revision, tree and latest commit, then caches the result with its timestamp', async () => {
    const tree = [
      { type: 'file', path: 'models/fa.tzf.gz', size: 35815690, lfs: { oid: 'd'.repeat(64), size: 35815690 } },
      { type: 'file', path: 'models/en-ru-uk.tzf.gz', size: 33400935, lfs: { oid: 'e'.repeat(64), size: 33400935 } },
    ];
    const { fetchImpl, calls } = mockCheckFetch({
      info: { sha: NEW_REV, lastModified: '2026-12-24T10:00:00.000Z' },
      tree,
      commits: [{ title: 'Refresh Persian and English packs', date: '2026-12-24T09:30:00.000Z' }],
    });
    const cache = await checkForModelUpdates({ fetchImpl, now: () => 42 });
    expect(cache.checkedAt).toBe(42);
    expect(cache.release).toEqual({
      revision: NEW_REV,
      lastModified: '2026-12-24T10:00:00.000Z',
      commitTitle: 'Refresh Persian and English packs',
      commitDate: '2026-12-24T09:30:00.000Z',
    });
    expect(Object.keys(cache.packs).sort()).toEqual(['en-ru-uk', 'fa']);
    expect(cache.packs.fa.gzBytes).toBe(35815690);
    expect(calls).toHaveLength(3);
    expect(calls[0]).toBe(`https://huggingface.co/api/models/${UPSTREAM.hfRepo}`);
    expect(calls[1]).toBe(`https://huggingface.co/api/models/${UPSTREAM.hfRepo}/tree/${NEW_REV}/models`);
    expect(calls[2]).toContain('/commits/main?limit=1');
    // Cached for offline display.
    expect(loadUpdateCache()).toEqual(cache);
    expect(storage.getItem(UPDATE_CACHE_KEY)).toContain(NEW_REV);
  });

  it('succeeds without release notes when the commits request fails, and rejects an empty pack list', async () => {
    const ok = await checkForModelUpdates({
      fetchImpl: mockCheckFetch({
        tree: [{ type: 'file', path: 'models/fa.tzf.gz', size: 10, lfs: { oid: 'd'.repeat(64), size: 10 } }],
        commits: null,
      }).fetchImpl,
    });
    // commits [] -> parseUpstreamCommit returns null, no throw
    expect(ok.release.commitTitle).toBeNull();
    expect(Object.keys(ok.packs)).toEqual(['fa']);

    await expect(checkForModelUpdates({ fetchImpl: mockCheckFetch({ tree: [] }).fetchImpl })).rejects.toThrow(
      /did not list any TinyASR language packs/,
    );
  });

  it('reports HTTP failures, unreadable responses, network failures and offline state clearly without caching', async () => {
    await expect(
      checkForModelUpdates({ fetchImpl: mockCheckFetch({ infoStatus: 503 }).fetchImpl }),
    ).rejects.toThrow(/HTTP 503/);
    await expect(
      checkForModelUpdates({
        fetchImpl: (async () => new Response('not json', { status: 200 })) as typeof fetch,
      }),
    ).rejects.toThrow(/unreadable response/);
    await expect(
      checkForModelUpdates({
        fetchImpl: (async () => {
          throw new TypeError('Failed to fetch');
        }) as typeof fetch,
      }),
    ).rejects.toThrow(/Could not reach Hugging Face/);
    // 404 on the tree request
    await expect(checkForModelUpdates({ fetchImpl: mockCheckFetch({ treeStatus: 404 }).fetchImpl })).rejects.toThrow(/HTTP 404/);
    expect(loadUpdateCache()).toBeNull();

    vi.stubGlobal('navigator', { onLine: false });
    let called = false;
    const fetchImpl = (async () => {
      called = true;
      return new Response('{}');
    }) as typeof fetch;
    await expect(checkForModelUpdates({ fetchImpl })).rejects.toThrow(/offline/i);
    expect(called).toBe(false);
  });

  it('loadUpdateCache rejects malformed or missing cache entries', () => {
    expect(loadUpdateCache()).toBeNull();
    storage.setItem(UPDATE_CACHE_KEY, '{not json');
    expect(loadUpdateCache()).toBeNull();
    storage.setItem(UPDATE_CACHE_KEY, JSON.stringify({ checkedAt: 'yesterday', release: { revision: NEW_REV } }));
    expect(loadUpdateCache()).toBeNull();
    storage.setItem(UPDATE_CACHE_KEY, JSON.stringify({ checkedAt: 1, release: { revision: 'short' } }));
    expect(loadUpdateCache()).toBeNull();
  });
});

// ---- revision and compatibility evaluation -------------------------------------------------------------------------

describe('evaluateModelUpdate (revision and content detection)', () => {
  const pinnedMeta: ModelMeta = {
    id: 'fa',
    file: 'fa.tzf.gz',
    sha256: MODEL.sha256,
    rawBytes: MODEL.rawBytes,
    gzBytes: MODEL.gzBytes,
    nameEn: MODEL.nameEn,
    installedAt: 1,
    source: '/models/fa.tzf.gz',
    sourceLabel: 'bundled preview copy',
  };

  it('reports "local" before any check, and for packs missing from the upstream tree', () => {
    const before = evaluateModelUpdate(MODEL, { ...pinnedMeta, upstreamRevision: OLD_REV, upstreamGzSha256: OLD_GZ_SHA }, null);
    expect(before.state).toBe('local');
    expect(before.latestRevision).toBeNull();
    const missing = evaluateModelUpdate(MODEL, { ...pinnedMeta, upstreamRevision: OLD_REV, upstreamGzSha256: OLD_GZ_SHA }, {
      checkedAt: 1,
      release: { revision: NEW_REV, lastModified: null, commitTitle: null, commitDate: null },
      packs: {},
    });
    expect(missing.state).toBe('local');
  });

  it('recognises an untouched catalog pin as up to date when upstream matches the pinned LFS hash', () => {
    const cache: UpdateCache = {
      checkedAt: 5,
      release: { revision: PINNED_UPSTREAM_REVISION, lastModified: null, commitTitle: null, commitDate: null },
      packs: { fa: { id: 'fa', file: 'fa.tzf.gz', ...PINNED_UPSTREAM.fa } },
    };
    const st = evaluateModelUpdate(MODEL, pinnedMeta, cache);
    expect(st.state).toBe('up-to-date');
    expect(st.installedRevision).toBe(PINNED_UPSTREAM_REVISION);
    expect(st.installedGzSha256).toBe(PINNED_UPSTREAM.fa.gzSha256);
  });

  it('detects a new upstream revision by content hash, not filename or compressed size', () => {
    const cache: UpdateCache = {
      checkedAt: 5,
      release: { revision: NEW_REV, lastModified: null, commitTitle: null, commitDate: null },
      packs: { fa: { id: 'fa', file: 'fa.tzf.gz', gzSha256: 'f'.repeat(64), gzBytes: MODEL.gzBytes } },
    };
    const pinned = evaluateModelUpdate(MODEL, pinnedMeta, cache);
    expect(pinned.state).toBe('update-available');
    expect(pinned.latestRevision).toBe(NEW_REV);
    expect(pinned.latestGzBytes).toBe(MODEL.gzBytes);

    // Installed from an update at an older revision -> still update-available.
    const updated = evaluateModelUpdate(MODEL, { ...pinnedMeta, upstreamRevision: OLD_REV, upstreamGzSha256: OLD_GZ_SHA }, cache);
    expect(updated.state).toBe('update-available');
    expect(updated.installedRevision).toBe(OLD_REV);

    // Installed from an update that already matches the latest LFS hash -> up to date, even at a different revision label.
    const fresh = evaluateModelUpdate(MODEL, { ...pinnedMeta, upstreamRevision: OLD_REV, upstreamGzSha256: 'f'.repeat(64) }, cache);
    expect(fresh.state).toBe('up-to-date');
    expect(fresh.installedRevision).toBe(OLD_REV);
  });

  it('marks revisions whose TZF version needs a newer runtime as "requires-app-update" until upstream changes', () => {
    const cache: UpdateCache = {
      checkedAt: 5,
      release: { revision: NEW_REV, lastModified: null, commitTitle: null, commitDate: null },
      packs: { fa: { id: 'fa', file: 'fa.tzf.gz', gzSha256: '9'.repeat(64), gzBytes: 50 } },
    };
    const meta: ModelMeta = {
      ...pinnedMeta,
      upstreamRevision: OLD_REV,
      upstreamGzSha256: OLD_GZ_SHA,
      incompatible: { gzSha256: '9'.repeat(64), tzfVersion: 8, revision: NEW_REV },
    };
    const st = evaluateModelUpdate(MODEL, meta, cache);
    expect(st.state).toBe('requires-app-update');
    expect(st.requiredTzfVersion).toBe(8);
    // A newer upstream revision is evaluated afresh instead of being hidden by the old error.
    const moved: UpdateCache = { ...cache, release: { ...cache.release, revision: THIRD_REV }, packs: { fa: { ...cache.packs.fa, gzSha256: 'b'.repeat(64) } } };
    expect(evaluateModelUpdate(MODEL, meta, moved).state).toBe('update-available');
    expect(evaluateModelUpdate(MODEL, { ...meta, incompatible: null }, cache).state).toBe('update-available');
  });
});

// ---- TZF compatibility ---------------------------------------------------------------------------------------------

describe('parseTzfVersion and runtime compatibility', () => {
  it('reads the TZF container magic TZF1..TZF7 and rejects non-TinyASR data', () => {
    for (let v = 1; v <= 7; v++) expect(parseTzfVersion(makeRaw(`TZF${v}`, 1))).toBe(v);
    expect(parseTzfVersion(makeRaw('TZF8', 1))).toBe(8);
    expect(parseTzfVersion(makeRaw('TZF0', 1))).toBeNull();
    expect(parseTzfVersion(new TextEncoder().encode('GGUF' + '\0'.repeat(12)))).toBeNull();
    expect(parseTzfVersion(new Uint8Array([0x54, 0x5a]))).toBeNull();
    expect(MAX_TZF_VERSION).toBe(7);
  });
});

// ---- update install, verification, activation and rollback ---------------------------------------------------------

describe('installModelUpdate (simulated upstream download)', () => {
  it('downloads, verifies the upstream SHA-256, stages, swaps atomically and keeps the previous copy for rollback', async () => {
    const oldRaw = makeRaw('TZF7', 1);
    const newRaw = makeRaw('TZF7', 90, 144);
    const oldMeta = await seedOld(oldRaw);
    const cache = await cacheFor(newRaw);
    const newGz = gz(newRaw);
    const calls: string[] = [];
    const phases: string[] = [];
    const res = await installModelUpdate(MODEL, cache, {
      ...hookIdle,
      fetchImpl: dlFetch(newGz, calls),
      onProgress: (p) => phases.push(p.phase),
      now: () => 5555,
    });
    expect(res.outcome).toBe('updated');
    expect(calls).toEqual([upstreamDownloadUrl(NEW_REV, FA_FILE)]);
    expect(phases).toContain('download');
    expect(phases).toContain('verify');
    expect(phases[phases.length - 1]).toBe('done');

    const meta = (await getModelMeta('fa'))!;
    const data = (await getModelData('fa'))!;
    expect(new Uint8Array(data)).toEqual(newRaw);
    expect(meta.sha256).toBe(await sha256Hex(ab(newRaw)));
    expect(meta.rawBytes).toBe(newRaw.byteLength);
    expect(meta.upstreamRevision).toBe(NEW_REV);
    expect(meta.upstreamGzSha256).toBe(cache.packs.fa.gzSha256);
    expect(meta.upstreamGzBytes).toBe(newGz.byteLength);
    expect(meta.tzfVersion).toBe(7);
    expect(meta.updatedAt).toBe(5555);
    expect(meta.incompatible).toBeNull();
    expect(meta.installedAt).toBe(oldMeta.installedAt);
    expect(meta.sourceLabel).toContain('Hugging Face');

    // Internal staging keys never leak into the installed list; backup is recorded separately.
    expect((await listInstalledModels()).map((m) => m.id)).toEqual(['fa']);
    expect(await getStagedModel('fa')).toBeNull();
    const backupMeta = (await getBackupMeta('fa'))!;
    expect(backupMeta.sha256).toBe(oldMeta.sha256);
    expect(backupMeta.rawBytes).toBe(oldRaw.byteLength);
    expect((await listBackupMetas()).map((m) => m.id)).toEqual(['fa']);
    // The new revision is now up to date for the same cache.
    expect(evaluateModelUpdate(MODEL, meta, cache).state).toBe('up-to-date');

    // Rollback restores the previous working copy and removes the backup.
    const restored = await rollbackModel('fa');
    expect(restored.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
    expect((await getModelMeta('fa'))!.upstreamRevision).toBe(OLD_REV);
  });

  it('restorePreviousModel (Settings/Models "Restore previous") unloads the engine model and rolls back', async () => {
    const oldRaw = makeRaw('TZF7', 2);
    const oldMeta = await seedOld(oldRaw);
    const newRaw = makeRaw('TZF7', 120);
    const cache = await cacheFor(newRaw);
    await installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: dlFetch(gz(newRaw)) });
    const restored = await restorePreviousModel('fa');
    expect(restored.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
  });

  it('rejects a download whose SHA-256 does not match the upstream manifest and keeps the installed model', async () => {
    const oldRaw = makeRaw('TZF7', 3);
    const oldMeta = await seedOld(oldRaw);
    const goodRaw = makeRaw('TZF7', 77);
    const cache = await cacheFor(goodRaw);
    // Same size as the manifest says, different bytes.
    const tampered = gz(makeRaw('TZF7', 78, goodRaw.byteLength));
    tampered[tampered.byteLength - 1] ^= 0x55;
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: dlFetch(tampered) })).rejects.toThrow(
      /Integrity check failed.*installed model was kept/,
    );
    expect((await getModelMeta('fa'))!.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
    expect(await getStagedModel('fa')).toBeNull();
  });

  it('rejects an interrupted or truncated download without touching the installed model', async () => {
    const oldRaw = makeRaw('TZF7', 4);
    const oldMeta = await seedOld(oldRaw);
    const newRaw = makeRaw('TZF7', 55, 256);
    const cache = await cacheFor(newRaw);
    const full = gz(newRaw);

    // A stream that errors midway.
    const failingFetch = (async () => {
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(full.slice(0, 20));
          controller.error(new Error('socket reset'));
        },
      });
      return new Response(stream, { status: 200 });
    }) as typeof fetch;
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: failingFetch })).rejects.toThrow(
      /download was interrupted.*installed model was kept/,
    );
    expect((await getModelMeta('fa'))!.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getStagedModel('fa')).toBeNull();
    expect(await getBackupMeta('fa')).toBeNull();

    // A response that ends early without an error.
    const shortFetch = (async () => new Response(full.slice(0, 20), { status: 200 })) as typeof fetch;
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: shortFetch })).rejects.toThrow(/received 20 of/);

    // A response that is longer than the manifest.
    const bigRaw = makeRaw('TZF7', 56, 400);
    const bigGz = gz(bigRaw);
    const smallCache = await cacheFor(newRaw, NEW_REV, { gzBytesOverride: 5 });
    await expect(installModelUpdate(MODEL, smallCache, { ...hookIdle, fetchImpl: dlFetch(bigGz) })).rejects.toThrow(
      /larger than the upstream manifest/,
    );
    expect(await getStagedModel('fa')).toBeNull();

    // HTTP error from the download host.
    const notFound = (async () => new Response('missing', { status: 404 })) as typeof fetch;
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: notFound })).rejects.toThrow(/no longer available/);
    const boom = (async () => new Response('err', { status: 502 })) as typeof fetch;
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: boom })).rejects.toThrow(/HTTP 502/);
    expect((await getModelData('fa'))!.byteLength).toBe(oldRaw.byteLength);
  });

  it('rejects corrupted gzip bytes, non-TinyASR payloads and corrupted staging, keeping the installed model', async () => {
    const oldRaw = makeRaw('TZF7', 5);
    const oldMeta = await seedOld(oldRaw);

    // Valid gzip SHA-256 in the manifest, but the payload is not valid gzip (magic + garbage).
    const corrupt = new Uint8Array([0x1f, 0x8b, 0x08, 0x00, 0xde, 0xad, 0xbe, 0xef]);
    const corruptSha = await sha256Hex(ab(corrupt));
    const corruptCache: UpdateCache = {
      checkedAt: 1,
      release: { revision: NEW_REV, lastModified: null, commitTitle: null, commitDate: null },
      packs: { fa: { id: 'fa', file: FA_FILE, gzSha256: corruptSha, gzBytes: corrupt.byteLength } },
    };
    await expect(installModelUpdate(MODEL, corruptCache, { ...hookIdle, fetchImpl: dlFetch(corrupt) })).rejects.toThrow(
      /not valid gzip data.*installed model was kept/,
    );

    // Valid gzip of a file that is not a TinyASR container.
    const notTzf = makeRaw('GGUF', 9);
    const notTzfCache = await cacheFor(notTzf);
    await expect(installModelUpdate(MODEL, notTzfCache, { ...hookIdle, fetchImpl: dlFetch(gz(notTzf)) })).rejects.toThrow(
      /not a valid TinyASR model file.*installed model was kept/,
    );

    expect(await getStagedModel('fa')).toBeNull();
    expect((await getModelMeta('fa'))!.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
  });

  it('blocks updates that need a newer TinyASR runtime and records the incompatible revision without installing it', async () => {
    const oldRaw = makeRaw('TZF7', 6);
    const oldMeta = await seedOld(oldRaw);
    const futureRaw = makeRaw('TZF8', 42, 128);
    const cache = await cacheFor(futureRaw);
    const res = await installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: dlFetch(gz(futureRaw)) });
    expect(res.outcome).toBe('requires-app-update');
    if (res.outcome === 'requires-app-update') expect(res.tzfVersion).toBe(8);
    const meta = (await getModelMeta('fa'))!;
    expect(meta.sha256).toBe(oldMeta.sha256);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(meta.incompatible).toEqual({ gzSha256: cache.packs.fa.gzSha256, tzfVersion: 8, revision: NEW_REV });
    expect(evaluateModelUpdate(MODEL, meta, cache).state).toBe('requires-app-update');
    expect(await getBackupMeta('fa')).toBeNull();

    // When upstream later ships a compatible pack, the stored incompatibility no longer hides it.
    const compatibleRaw = makeRaw('TZF7', 43, 160);
    const newer = await cacheFor(compatibleRaw, THIRD_REV);
    expect(evaluateModelUpdate(MODEL, meta, newer).state).toBe('update-available');
    const ok = await installModelUpdate(MODEL, newer, { ...hookIdle, fetchImpl: dlFetch(gz(compatibleRaw)) });
    expect(ok.outcome).toBe('updated');
    expect((await getModelMeta('fa'))!.incompatible).toBeNull();
  });

  it('records the new revision without rewriting bytes when upstream only repackaged the same content', async () => {
    const oldRaw = makeRaw('TZF7', 7, 512);
    const oldMeta = await seedOld(oldRaw);
    const cache = await cacheFor(oldRaw, NEW_REV, { level: 1 });
    expect(cache.packs.fa.gzSha256).not.toBe(OLD_GZ_SHA);
    const repacked = gz(oldRaw, 1);
    expect(await sha256Hex(ab(repacked))).toBe(cache.packs.fa.gzSha256);
    const res = await installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: dlFetch(repacked) });
    expect(res.outcome).toBe('unchanged');
    const meta = (await getModelMeta('fa'))!;
    expect(meta.sha256).toBe(oldMeta.sha256);
    expect(meta.upstreamRevision).toBe(NEW_REV);
    expect(meta.upstreamGzSha256).toBe(cache.packs.fa.gzSha256);
    expect(meta.upstreamGzBytes).toBe(repacked.byteLength);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
  });

  it('blocks replacement while a transcription is active (and reports every busy state)', async () => {
    const oldRaw = makeRaw('TZF7', 8);
    const oldMeta = await seedOld(oldRaw);
    const newRaw = makeRaw('TZF7', 88);
    const cache = await cacheFor(newRaw);
    const calls: string[] = [];
    await expect(
      installModelUpdate(MODEL, cache, { isBusy: () => true, assertSpace: async () => undefined, beforeActivate: async () => undefined, fetchImpl: dlFetch(gz(newRaw), calls) }),
    ).rejects.toThrow(/active transcription is using the models/);
    expect(calls).toEqual([]);
    expect((await getModelMeta('fa'))!.sha256).toBe(oldMeta.sha256);

    for (const s of ['starting', 'listening', 'paused', 'stopping', 'refining']) {
      expect(isTranscriptionActive(s, []), s).toBe(true);
    }
    expect(isTranscriptionActive('idle', [])).toBe(false);
    expect(isTranscriptionActive('done', [])).toBe(false);
    expect(isTranscriptionActive('error', [])).toBe(false);
    expect(isTranscriptionActive('idle', [{ status: 'running' }])).toBe(true);
    expect(isTranscriptionActive('idle', [{ status: 'queued' }])).toBe(true);
    expect(isTranscriptionActive('idle', [{ status: 'done' }, { status: 'error' }, { status: 'cancelled' }])).toBe(false);
  });

  it('refuses to run offline, without the model installed, or when storage is insufficient', async () => {
    const oldRaw = makeRaw('TZF7', 9);
    const oldMeta = await seedOld(oldRaw);
    const newRaw = makeRaw('TZF7', 99);
    const cache = await cacheFor(newRaw);
    let fetched = 0;
    const fetchImpl = (async () => {
      fetched++;
      return new Response(ab(gz(newRaw)));
    }) as typeof fetch;

    // Storage check runs before any download.
    await expect(
      installModelUpdate(MODEL, cache, {
        ...hookIdle,
        fetchImpl,
        assertSpace: async () => {
          throw new Error('Not enough storage: about 100 MB is needed but only 10 MB is free.');
        },
      }),
    ).rejects.toThrow(/Not enough storage/);
    expect(fetched).toBe(0);

    // Offline: the request is not even attempted.
    vi.stubGlobal('navigator', { onLine: false });
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl })).rejects.toThrow(/offline/i);
    expect(fetched).toBe(0);
    vi.stubGlobal('navigator', { onLine: true });

    // Aborted request (user cancelled before it started).
    const ac = new AbortController();
    ac.abort();
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, signal: ac.signal, fetchImpl })).rejects.toMatchObject({ name: 'AbortError' });
    expect(fetched).toBe(0);

    // Not installed.
    await deleteModel('fa');
    await expect(installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl })).rejects.toThrow(/not installed/);
    expect(fetched).toBe(0);
    expect(await getModelMeta('fa')).toBeNull();

    // A failed unload/pre-activation hook clears staging and keeps the old model.
    await seedOld(oldRaw);
    await expect(
      installModelUpdate(MODEL, cache, {
        ...hookIdle,
        fetchImpl,
        beforeActivate: async () => {
          throw new Error('worker busy');
        },
      }),
    ).rejects.toThrow(/Could not activate the update.*installed model was kept/);
    expect(await getStagedModel('fa')).toBeNull();
    expect((await getModelMeta('fa'))!.sha256).toBe(oldMeta.sha256);
    expect(await getBackupMeta('fa')).toBeNull();
  });

  it('assertSpaceForUpdate budgets for the staged pack and the backup of the previous version', async () => {
    let usage = 40_000_000;
    let quota = 130_000_000;
    const est = vi.fn(async () => ({ usage, quota }));
    vi.stubGlobal('navigator', { onLine: true, storage: { estimate: est, persisted: async () => false } });
    // 90 MB free, 40 MB pack -> needs 100 MB (2.5x the pack): rejected with a readable message.
    await expect(assertSpaceForUpdate(40_000_000)).rejects.toThrow(/Not enough storage: about 100 MB is needed but only 90 MB is free/);
    // 120 MB free -> accepted.
    usage = 20_000_000;
    quota = 140_000_000;
    await expect(assertSpaceForUpdate(40_000_000)).resolves.toBeUndefined();
  });

  it('recovers from a damaged updated pack by restoring the previous version automatically', async () => {
    const oldRaw = makeRaw('TZF7', 10);
    const newRaw = makeRaw('TZF7', 100);
    await seedOld(oldRaw);
    const cache = await cacheFor(newRaw);
    await installModelUpdate(MODEL, cache, { ...hookIdle, fetchImpl: dlFetch(gz(newRaw)) });
    // Simulate damaged updated bytes in storage.
    await putModel({ ...(await getModelMeta('fa'))! }, ab(makeRaw('TZF7', 0xee, newRaw.byteLength)));
    const state = await verifyInstalledModelState(MODEL);
    expect(state).toBe('restored');
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(oldRaw);
    expect(await getBackupMeta('fa')).toBeNull();
    expect(await verifyInstalledModelState(MODEL)).toBe('ok');

    // A second damaged pack with no backup is removed.
    await putModel({ ...(await getModelMeta('fa'))! }, ab(makeRaw('TZF7', 0xdd, oldRaw.byteLength)));
    expect(await verifyInstalledModelState(MODEL)).toBe('removed');
    expect(await getModelMeta('fa')).toBeNull();
  });
});

// ---- store-level atomic activation / rollback primitives -----------------------------------------------------------

describe('staged activation and rollback store primitives', () => {
  it('activateStagedModel keeps the old record as a backup, hides internal keys and supports discardBackup', async () => {
    const oldRaw = makeRaw('TZF7', 11);
    const oldMeta = await seedOld(oldRaw);
    const newRaw = makeRaw('TZF7', 111, 128);
    const newSha = await sha256Hex(ab(newRaw));
    const nextMeta: ModelMeta = { ...oldMeta, sha256: newSha, rawBytes: newRaw.byteLength, upstreamRevision: NEW_REV, updatedAt: 999 };
    await putStagedModel('fa', ab(newRaw));
    await activateStagedModel('fa', nextMeta, ab(newRaw));
    expect(await getStagedModel('fa')).toBeNull();
    expect((await getModelMeta('fa'))!.sha256).toBe(newSha);
    expect(new Uint8Array((await getModelData('fa'))!)).toEqual(newRaw);
    expect((await getBackupMeta('fa'))!.sha256).toBe(oldMeta.sha256);
    // Internal keys are not listed as installed models.
    expect((await listInstalledModels()).map((m) => m.id)).toEqual(['fa']);
    // Patch metadata in place without touching the stored bytes.
    expect((await patchModelMeta('fa', { tzfVersion: 7 }))!.tzfVersion).toBe(7);
    expect(await patchModelMeta('missing', { tzfVersion: 7 })).toBeNull();
    await discardBackup('fa');
    expect(await getBackupMeta('fa')).toBeNull();
    await discardBackup('fa'); // idempotent
    await deleteModel('fa');
    expect(await getModelMeta('fa')).toBeNull();
    expect(await getModelData('fa')).toBeNull();
    await expect(rollbackModel('fa')).rejects.toThrow(/No previous version/);
  });

  it('new installs record the pinned upstream revision, still verify against the catalog, and compare with pinned upstream identity', async () => {
    // Uses the real bundled preview pack so the catalog SHA-256 check runs for real (no network).
    const gzBytes = new Uint8Array(readFileSync(join(process.cwd(), 'public', 'models', 'fa.tzf.gz')));
    const fetchImpl = (async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url === '/models/fa.tzf.gz') return new Response(gzBytes.slice(), { status: 200, headers: { 'content-length': String(gzBytes.byteLength) } });
      return new Response('missing', { status: 404 });
    }) as typeof fetch;
    vi.stubGlobal('fetch', fetchImpl);
    const res = await installModel(MODEL, { ...DEFAULT_SETTINGS, modelSourceMode: 'auto' }, () => undefined);
    expect(res.sourceLabel).toBe('bundled preview copy');
    expect(res.meta.upstreamRevision).toBe(UPSTREAM.hfRevision);
    expect(res.meta.sha256).toBe(MODEL.sha256);
    expect(res.meta.rawBytes).toBe(MODEL.rawBytes);
    const stored = (await getModelData('fa'))!;
    expect(stored.byteLength).toBe(MODEL.rawBytes);
    // The stored bytes are verified against the catalog pin.
    expect(await verifyInstalledModelState(MODEL)).toBe('ok');
    // A cache with the pinned upstream gzip identity reports up to date even though the bundled .gz bytes differ.
    const cache: UpdateCache = {
      checkedAt: 1,
      release: { revision: PINNED_UPSTREAM_REVISION, lastModified: null, commitTitle: null, commitDate: null },
      packs: { fa: { id: 'fa', file: FA_FILE, ...PINNED_UPSTREAM.fa } },
    };
    expect(evaluateModelUpdate(MODEL, res.meta, cache).state).toBe('up-to-date');
    await deleteModel('fa');
  });
});
