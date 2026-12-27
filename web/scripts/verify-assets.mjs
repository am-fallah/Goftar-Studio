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
const ffmpeg = JSON.parse(fs.readFileSync(path.join(root, 'upstream/ffmpeg.lock.json'), 'utf8'));
for (const [file, hash] of Object.entries(ffmpeg)) {
  check('ffmpeg/' + file, path.join(root, 'public/ffmpeg', file), hash, false);
}
// Both approved builds include these packs. Also check any optional local packs.
for (const id of Object.keys(probe.models)) {
  const p = path.join(root, 'public/models', `${id}.tzf.gz`);
  if (['fa', 'en-ru-uk'].includes(id) || fs.existsSync(p)) check(`bundled/${id}.tzf.gz`, p, probe.models[id].sha256, true);
}
const lock = JSON.parse(fs.readFileSync(path.join(root, 'upstream/tinyasr.lock.json'), 'utf8'));
if (probe.tinyasr.commit !== lock.revision) throw new Error('TinyASR revision mismatch');
for (const [file, hash] of Object.entries(lock.files)) {
  const name = file.endsWith('.wasm') ? file.replace('web/', 'runtime/') : file;
  if (name.startsWith('models/') || name.startsWith('runtime/')) {
    check(name, path.join(root, 'public', name), hash, false);
  }
}
if (failed) { console.error(`\n${failed} asset check(s) failed.`); process.exit(1); }
console.log('\nAll required assets match the pinned upstream checksums.');
