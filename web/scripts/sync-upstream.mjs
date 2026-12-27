#!/usr/bin/env node
// Copies pinned TinyASR WebAssembly builds, core runtime assets and the bundled preview language packs
// from a pinned source directory into public/, verifying every byte against upstream/probe.json.
//
// Usage: node scripts/sync-upstream.mjs --from /path/to/dkaraush/tinyasr [--all-models]
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const probe = JSON.parse(fs.readFileSync(path.join(root, 'upstream/probe.json'), 'utf8'));
const args = process.argv.slice(2);
const fromIdx = args.indexOf('--from');
const from = path.resolve(fromIdx >= 0 ? args[fromIdx + 1] : process.env.TINYASR_UPSTREAM || 'vendor/tinyasr');
const allModels = args.includes('--all-models');
const BUNDLED_MODELS = ['fa', 'en-ru-uk'];

if (!fs.existsSync(path.join(from, 'web/tinyasr.wasm'))) {
  console.error('Missing TinyASR input. Run python3 scripts/sync-dependencies.py web at the repository root.');
  process.exit(1);
}

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const gunzip = (buf) => (buf[0] === 0x1f && buf[1] === 0x8b ? zlib.gunzipSync(buf) : buf);
let copied = 0;
let bytes = 0;

function copy(fromFile, toFile, expectedSha, label, gzipped = false) {
  const buf = fs.readFileSync(fromFile);
  const actual = sha256(gzipped ? gunzip(buf) : buf);
  if (actual !== expectedSha) throw new Error(`${label}: checksum mismatch\n  expected ${expectedSha}\n  actual   ${actual}\n  file     ${fromFile}`);
  fs.mkdirSync(path.dirname(toFile), { recursive: true });
  fs.writeFileSync(toFile, buf);
  copied++;
  bytes += buf.length;
  return buf.length;
}

// 1. WebAssembly runtime builds
for (const [name, info] of Object.entries(probe.runtime)) {
  copy(path.join(from, 'web', name), path.join(root, 'public/runtime', name), info.sha256, name);
}

// 2. Core assets (Silero VAD, tinypar, tinylid) — always required, small
for (const [name, info] of Object.entries(probe.coreAssets)) {
  copy(path.join(from, 'models', info.file), path.join(root, 'public/models', info.file), info.sha256, `${name} (uncompressed)`, true);
}

// 3. Bundled preview language packs (uncompressed checksum verified, same as the model manager does at install time)
const modelIds = allModels ? Object.keys(probe.models) : BUNDLED_MODELS;
for (const id of modelIds) {
  const info = probe.models[id];
  const target = path.join(root, 'public/models', `${id}.tzf.gz`);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  const raw = fs.readFileSync(path.join(from, 'models', `${id}.tzf.gz`));
  const rawSha = sha256(gunzip(raw));
  if (rawSha !== info.sha256) throw new Error(`${id}: uncompressed checksum mismatch`);
  fs.writeFileSync(target, raw);
  copied++;
  bytes += raw.length;
}

// 4. FFmpeg WASM core (optional fallback decoder for containers/codecs the browser cannot decode natively)
//    The ESM core is served from /ffmpeg/esm/ and loaded with dynamic import() by the module worker; the worker and its
//    two small dependencies are copied next to it so their relative imports resolve without bundling.
const ffCoreDir = path.join(root, 'node_modules/@ffmpeg/core/dist/esm');
const ffWorkerDir = path.join(root, 'node_modules/@ffmpeg/ffmpeg/dist/esm');
const ffDest = path.join(root, 'public/ffmpeg');
const ffLock = JSON.parse(fs.readFileSync(path.join(root, 'upstream/ffmpeg.lock.json'), 'utf8'));
fs.mkdirSync(path.join(ffDest, 'esm'), { recursive: true });
fs.mkdirSync(path.join(ffDest, 'ffmpeg'), { recursive: true });
for (const f of ['ffmpeg-core.js', 'ffmpeg-core.wasm']) {
  const src = path.join(ffCoreDir, f);
  if (!fs.existsSync(src)) throw new Error(`Missing ${src} — run npm install first`);
  copy(src, path.join(ffDest, 'esm', f), ffLock['esm/' + f], f);
}
for (const f of ['worker.js', 'const.js', 'errors.js']) {
  const src = path.join(ffWorkerDir, f);
  copy(src, path.join(ffDest, 'ffmpeg', f), ffLock['ffmpeg/' + f], f);
}
const ffPkg = JSON.parse(fs.readFileSync(path.join(root, 'node_modules/@ffmpeg/core/package.json'), 'utf8'));
const ffWrap = JSON.parse(fs.readFileSync(path.join(root, 'node_modules/@ffmpeg/ffmpeg/package.json'), 'utf8'));
fs.writeFileSync(
  path.join(ffDest, 'ffmpeg-core.manifest.json'),
  JSON.stringify(
    {
      core: { name: ffPkg.name, version: ffPkg.version, license: ffPkg.license },
      wrapper: { name: ffWrap.name, version: ffWrap.version, license: ffWrap.license },
      files: ['esm/ffmpeg-core.js', 'esm/ffmpeg-core.wasm', 'ffmpeg/worker.js', 'ffmpeg/const.js', 'ffmpeg/errors.js'],
    },
    null,
    2,
  ) + '\n',
);

console.log(`Synced ${copied} files (${(bytes / 1e6).toFixed(1)} MB) from ${from}`);
console.log(`  WASM builds : ${Object.keys(probe.runtime).join(', ')}`);
console.log(`  Core assets : ${Object.keys(probe.coreAssets).join(', ')}`);
console.log(`  Language packs bundled for local preview: ${modelIds.join(', ')}`);
console.log(`  FFmpeg core : @ffmpeg/core@${ffPkg.version} (${ffPkg.license})`);
