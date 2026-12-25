#!/usr/bin/env node
// Verifies that the runtime files and bundled models in public/ match the pinned checksums in upstream/probe.json.
// Runs offline and needs no upstream checkout. Exit code 1 on any mismatch or missing required asset.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const probe = JSON.parse(fs.readFileSync(path.join(root, 'upstream/probe.json'), 'utf8'));
const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const gunzip = (buf) => (buf[0] === 0x1f && buf[1] === 0x8b ? zlib.gunzipSync(buf) : buf);
let failed = 0;

function check(label, file, expected, raw) {
  if (!fs.existsSync(file)) {
    console.error(`MISSING  ${label} (${path.relative(root, file)})`);
    failed++;
    return;
  }
  const buf = fs.readFileSync(file);
  const actual = sha256(raw ? gunzip(buf) : buf);
  if (actual !== expected) {
    console.error(`MISMATCH ${label}: expected ${expected.slice(0, 16)}… got ${actual.slice(0, 16)}…`);
    failed++;
  } else {
    console.log(`ok       ${label} (${(buf.length / 1e6).toFixed(2)} MB)`);
  }
}

for (const [name, info] of Object.entries(probe.runtime)) check(`runtime/${name}`, path.join(root, 'public/runtime', name), info.sha256, false);
for (const [name, info] of Object.entries(probe.coreAssets)) check(`core/${name}`, path.join(root, 'public/models', info.file), info.sha256, true);
for (const f of ['esm/ffmpeg-core.js', 'esm/ffmpeg-core.wasm', 'ffmpeg/worker.js', 'ffmpeg/const.js', 'ffmpeg/errors.js']) {
  const p = path.join(root, 'public/ffmpeg', f);
  if (!fs.existsSync(p)) { console.error(`MISSING  ffmpeg/${f} — run npm run sync:upstream`); failed++; }
  else console.log(`ok       ffmpeg/${f} (${(fs.statSync(p).size / 1e6).toFixed(2)} MB)`);
}
// Bundled language packs are optional in a deployment; verify any that are present.
for (const id of Object.keys(probe.models)) {
  const p = path.join(root, 'public/models', `${id}.tzf.gz`);
  if (fs.existsSync(p)) check(`bundled/${id}.tzf.gz`, p, probe.models[id].sha256, true);
}
if (failed) { console.error(`\n${failed} asset check(s) failed.`); process.exit(1); }
console.log('\nAll present assets match the pinned upstream checksums.');
