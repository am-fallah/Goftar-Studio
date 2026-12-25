// REAL upstream connectivity check (opt-in, NOT part of the deterministic suite).
//
// Every other test simulates Hugging Face with mocked responses. This file talks to the real authoritative
// distribution at https://huggingface.co/TelegramMessenger/TinyASR and only runs when explicitly enabled:
//
//   GOFTAR_LIVE_UPSTREAM=1 npx vitest run tests/unit/upstream-live.test.ts
//
// It requires network access and is skipped by default so offline CI stays deterministic.

import { describe, expect, it } from 'vitest';
import { UPSTREAM } from '../../src/lib/models/catalog';
import { checkForModelUpdates, upstreamDownloadUrl } from '../../src/lib/models/updates';
import { PINNED_UPSTREAM } from '../../src/lib/models/pinned-upstream';

const LIVE = process.env.GOFTAR_LIVE_UPSTREAM === '1';

describe.skipIf(!LIVE)('LIVE upstream connectivity (real Hugging Face API)', () => {
  it('reads the authoritative TinyASR repository revision, pack tree with LFS hashes, and release info', async () => {
    const cache = await checkForModelUpdates({ timeoutMs: 40_000 });
    // Revision is a real 40-hex commit SHA and the repository is the pinned authoritative one.
    expect(UPSTREAM.hfRepo).toBe('TelegramMessenger/TinyASR');
    expect(cache.release.revision).toMatch(/^[0-9a-f]{40}$/);
    expect(cache.checkedAt).toBeGreaterThan(1_600_000_000_000);
    // All 38 catalog packs are still published with a Git LFS SHA-256 and a plausible size.
    const ids = Object.keys(cache.packs);
    expect(ids.length).toBeGreaterThanOrEqual(38);
    for (const id of ['fa', 'en-ru-uk', 'fr-de', 'ar', 'zh']) {
      const pack = cache.packs[id];
      expect(pack, id).toBeTruthy();
      expect(pack.gzSha256, id).toMatch(/^[0-9a-f]{64}$/);
      expect(pack.gzBytes, id).toBeGreaterThan(10_000_000);
      expect(pack.gzBytes, id).toBeLessThan(80_000_000);
    }
    // Report how the live repository compares with this build's pin (informational, not an assertion:
    // upstream is allowed to publish newer revisions after the app was built).
    const fa = cache.packs.fa;
    const sameAsPin = fa.gzSha256 === PINNED_UPSTREAM.fa.gzSha256;
    const sameRevision = cache.release.revision === UPSTREAM.hfRevision;
    console.info(
      `[live-upstream] repo=${UPSTREAM.hfRepo} revision=${cache.release.revision} ` +
        `(pinned ${UPSTREAM.hfRevision}, ${sameRevision ? 'same' : 'moved'}) ` +
        `packs=${ids.length} fa.gz=${fa.gzBytes}B lfs=${fa.gzSha256.slice(0, 12)}… ` +
        `(pinned fa lfs ${PINNED_UPSTREAM.fa.gzSha256.slice(0, 12)}…, ${sameAsPin ? 'same' : 'republished'}) ` +
        `latestCommit=${JSON.stringify(cache.release.commitTitle)} at ${cache.release.commitDate ?? 'unknown date'}`,
    );
    if (sameRevision && sameAsPin) {
      // Same revision and same content hash: the pins in this build are consistent with live upstream.
      expect(fa.gzBytes).toBe(PINNED_UPSTREAM.fa.gzBytes);
    }
  }, 90_000);

  it('the resolve download URL of a pack at the live revision is reachable (HEAD only, no pack download)', async () => {
    const cache = await checkForModelUpdates({ timeoutMs: 40_000 });
    const pack = cache.packs.fa;
    const url = upstreamDownloadUrl(cache.release.revision, pack.file);
    const res = await fetch(url, { method: 'HEAD', redirect: 'follow', signal: AbortSignal.timeout(40_000) });
    expect(res.status).toBe(200);
    const len = Number(res.headers.get('content-length')) || 0;
    expect(len).toBe(pack.gzBytes);
  }, 90_000);
});
