// Emits the GPL-3.0-or-later corresponding-source archives into dist/source/ at build time.
// Pure Node (no tar dependency, no shelling out), deterministic, and split so every archive stays below
// common static-host single-file limits (each file is well under 100 MB).
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import crypto from 'node:crypto';

const CODE_ENTRIES = [
  '.gitignore',
  '.vercelignore',
  'README.md',
  'LICENSE',
  'NOTICE',
  'index.html',
  'package.json',
  'package-lock.json',
  'tsconfig.json',
  'vite.config.ts',
  'playwright.config.ts',
  'vercel.json',
  'src',
  'scripts',
  'tests/unit',
  'tests/e2e',
  'tests/fixtures/README.md',
  'tests/fixtures/audio/README.md',
  'tests/fixtures/manifest.json',
  'tests/fixtures/audio/fa-competition.wav',
  'tests/fixtures/audio/fa-scientists.wav',
  'tests/fixtures/audio/en-islands.wav',
  'tests/fixtures/audio/en-satellite.wav',
  'upstream',
  'docs/licensing.md',
  'public/icons',
  'public/legal',
  'public/manifest.webmanifest',
];

const BINARY_GROUPS = [
  { suffix: 'runtime-models', entries: ['public/runtime', 'public/models'], label: 'pinned TinyASR WASM runtime, core assets and bundled preview language packs' },
  { suffix: 'ffmpeg', entries: ['public/ffmpeg'], label: 'pinned FFmpeg WASM core and wrapper files' },
];

function tarHeader(name, size, mode, type) {
  const buf = Buffer.alloc(512);
  let prefix = '';
  if (Buffer.byteLength(name) > 100) {
    for (let i = 0; i < name.length; i++) {
      if (name[i] !== '/') continue;
      const p = name.slice(0, i);
      const s = name.slice(i + 1);
      if (Buffer.byteLength(p) <= 155 && Buffer.byteLength(s) <= 100 && s.length > 0) prefix = p;
    }
    if (!prefix) throw new Error(`source archive: path too long for ustar: ${name}`);
    name = name.slice(prefix.length + 1);
  }
  buf.write(name, 0, 100, 'utf8');
  buf.write(mode.toString(8).padStart(7, '0') + '\0', 100, 8, 'ascii');
  buf.write('0000000\0', 108, 8, 'ascii');
  buf.write('0000000\0', 116, 8, 'ascii');
  buf.write(size.toString(8).padStart(11, '0') + '\0', 124, 12, 'ascii');
  buf.write('00000000000\0', 136, 12, 'ascii');
  buf.write('        ', 148, 8, 'ascii');
  buf.write(type, 156, 1, 'ascii');
  buf.write('ustar\0', 257, 6, 'ascii');
  buf.write('00', 263, 2, 'ascii');
  buf.write('0000000\0', 329, 8, 'ascii');
  buf.write('0000000\0', 337, 8, 'ascii');
  buf.write(prefix, 345, 155, 'utf8');
  let sum = 0;
  for (let i = 0; i < 512; i++) sum += buf[i];
  buf.write(sum.toString(8).padStart(6, '0') + '\0 ', 148, 8, 'ascii');
  return buf;
}

function collectFiles(root, entry, out) {
  const rel = entry.split(path.sep).join('/');
  if (rel === 'tests/fixtures/generated' || rel === 'public/source') return;
  const abs = path.join(root, entry);
  if (!fs.existsSync(abs)) throw new Error('Missing source input: ' + rel);
  const st = fs.lstatSync(abs);
  if (st.isSymbolicLink()) throw new Error('Unexpected symlink: ' + rel);
  if (st.isFile()) {
    if (/\.(?:mp[34]|mov|m4a|webm|mkv|avi|flac|sqlite|pem|key|dmg|log|zip|goftar\.json)$/i.test(rel)
      || path.basename(abs).startsWith('.env')) throw new Error('Unexpected source input: ' + rel);
    if (path.basename(abs) === '.DS_Store') return;
    out.push({ rel: entry.split(path.sep).join('/'), abs, size: st.size });
    return;
  }
  if (!st.isDirectory()) return;
  const names = fs.readdirSync(abs).sort();
  for (const n of names) {
    if (n === '.DS_Store') continue;
    collectFiles(root, path.join(entry, n), out);
  }
}

function tarGz(root, entries) {
  const files = [];
  for (const e of entries) collectFiles(root, e, files);
  files.sort((a, b) => a.rel.localeCompare(b.rel));
  const chunks = [];
  const seenDirs = new Set();
  const addDirs = (rel) => {
    const parts = rel.split('/');
    for (let i = 1; i < parts.length; i++) {
      const d = parts.slice(0, i).join('/') + '/';
      if (seenDirs.has(d)) continue;
      seenDirs.add(d);
      chunks.push(tarHeader(d, 0, 0o755, '5'));
    }
  };
  for (const f of files) {
    addDirs(f.rel);
    chunks.push(tarHeader(f.rel, f.size, f.rel.endsWith('/build.sh') ? 0o755 : 0o644, '0'));
    chunks.push(fs.readFileSync(f.abs));
    const pad = (512 - (f.size % 512)) % 512;
    if (pad) chunks.push(Buffer.alloc(pad));
  }
  chunks.push(Buffer.alloc(1024));
  return zlib.gzipSync(Buffer.concat(chunks), { level: 9 });
}

export function writeSourceArchives(root, outDir) {
  const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  const version = pkg.version;
  fs.mkdirSync(outDir, { recursive: true });
  for (const f of fs.readdirSync(outDir)) {
    if (f.endsWith('.tar.gz') || f === 'README.txt' || f === 'SHA256SUMS') fs.rmSync(path.join(outDir, f), { force: true });
  }
  const tiny = JSON.parse(fs.readFileSync(path.join(root, 'upstream/tinyasr.lock.json'), 'utf8'));
  const engineSource = [];
  for (const [file, hash] of Object.entries(tiny.files)) {
    if (file.startsWith('models/') || file.endsWith('.wasm')) continue;
    const rel = 'vendor/tinyasr/' + file;
    const input = fs.readFileSync(path.join(root, rel));
    if (crypto.createHash('sha256').update(input).digest('hex') !== hash) {
      throw new Error('Unexpected TinyASR source: ' + file);
    }
    engineSource.push(rel);
  }
  const written = [];
  const emit = (name, entries, label) => {
    const data = tarGz(root, entries);
    fs.writeFileSync(path.join(outDir, name), data);
    written.push({ name, bytes: data.length, sha256: crypto.createHash('sha256').update(data).digest('hex'), label });
  };
  emit(`goftar-studio-${version}-source.tar.gz`, [...CODE_ENTRIES, ...engineSource], 'Goftar Studio and TinyASR source, build scripts, tests, documentation, upstream metadata and notices');
  for (const g of BINARY_GROUPS) emit(`goftar-studio-${version}-${g.suffix}.tar.gz`, g.entries, g.label);

  const readme = [
    `Goftar Studio ${version} | corresponding source`,
    '=================================================',
    '',
    'Goftar Studio is GPL-3.0-or-later. See LICENSE, NOTICE and docs/licensing.md.',
    'These archives contain project inputs and the prebuilt FFmpeg web runtime.',
    'Before distributing binaries, also provide matching upstream and codec sources.',
    '',
    'Extract all archives at the repository root (they contain non-overlapping paths), then run:',
    '  npm ci',
    '  npm run build',
    '',
    'Archives:',
    ...written.map((w) => `  ${w.name}  (${(w.bytes / 1e6).toFixed(2)} MB)  | ${w.label}`),
    '',
    'Upstream components and pinned revisions are listed in NOTICE and docs/licensing.md.',
    '  TinyASR: https://github.com/dkaraush/tinyasr @ 39021c5372df3d311c9968583c60331e03ab097b',
    '  TinyASR models: https://huggingface.co/TelegramMessenger/TinyASR @ 7a22af6ecb5b28aab96afb92be6b528b079a4d7d',
    '  FFmpeg WASM: https://github.com/ffmpegwasm/ffmpeg.wasm/tree/v12.15 (@ffmpeg/core 0.12.10, @ffmpeg/ffmpeg 0.12.15)',
    '  Vazirmatn: https://github.com/rastikerdar/vazirmatn (OFL-1.1)',
    '',
  ].join('\n');
  fs.writeFileSync(path.join(outDir, 'README.txt'), readme);
  fs.writeFileSync(path.join(outDir, 'SHA256SUMS'), written.map((w) => `${w.sha256}  ${w.name}`).join('\n') + '\n');
  return written;
}
