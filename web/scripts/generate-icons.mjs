// Generates the PWA / favicon assets in public/icons from code (no image libraries needed).
// Pure Node: rasterises the Goftar logo (rounded tile with a gradient and a white waveform glyph) with
// 2×2 supersampling and writes PNGs with zlib. Run: node scripts/generate-icons.mjs

import { deflateSync } from 'node:zlib';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const outDir = join(root, 'public', 'icons');
mkdirSync(outDir, { recursive: true });

// ---- PNG encoding ------------------------------------------------------------------------------------------------

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const typeBuf = Buffer.from(type, 'ascii');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
  return Buffer.concat([len, typeBuf, data, crc]);
}

function encodePng(width, height, rgba) {
  const stride = width * 4;
  const raw = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y++) {
    raw[y * (stride + 1)] = 0; // filter: none
    rgba.copy(raw, y * (stride + 1) + 1, y * stride, (y + 1) * stride);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // colour type RGBA
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', ihdr),
    chunk('IDAT', deflateSync(raw, { level: 9 })),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

// ---- Vector rasterisation ----------------------------------------------------------------------------------------

const clamp01 = (v) => Math.max(0, Math.min(1, v));
const lerp = (a, b, t) => a + (b - a) * t;
const smooth = (edge0, edge1, x) => {
  const t = clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
};

// Glyph polyline in the 32-unit logo space (matches <Logo/> in src/components/Icons.tsx).
const GLYPH = [
  [8, 16.5],
  [10.2, 16.5],
  [11.8, 11.3],
  [14.4, 20.9],
  [16.6, 13.9],
  [18, 16.5],
  [24, 16.5],
];
const STROKE_W = 2.1;

function distToSegment(px, py, ax, ay, bx, by) {
  const dx = bx - ax;
  const dy = by - ay;
  const len2 = dx * dx + dy * dy || 1;
  const t = clamp01(((px - ax) * dx + (py - ay) * dy) / len2);
  const cx = ax + dx * t;
  const cy = ay + dy * t;
  return Math.hypot(px - cx, py - cy);
}

function roundedRectSdf(px, py, cx, cy, half, r) {
  const qx = Math.abs(px - cx) - half + r;
  const qy = Math.abs(py - cy) - half + r;
  return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
}

/** Sample one point in 32-unit space → [r,g,b,a] (0..1). */
function sample(x, y, { maskable }) {
  // Background tile
  const radius = maskable ? 0 : 7.2;
  const tileHalf = maskable ? 16 : 15.4;
  const dTile = roundedRectSdf(x, y, 16, 16, tileHalf, radius);
  const tileA = 1 - smooth(-0.06, 0.06, dTile);
  // Soft drop shading + gradient
  const g = clamp01((x + y) / 64);
  let r = lerp(0x6b / 255, 0x3f / 255, g);
  let gr = lerp(0x6e / 255, 0x3f / 255, g);
  let b = lerp(0xf0 / 255, 0xb8 / 255, g);
  // Subtle top highlight
  const hl = clamp01(1 - (x * 0.35 + y) / 26) * 0.16;
  r = lerp(r, 1, hl);
  gr = lerp(gr, 1, hl);
  b = lerp(b, 1, hl);

  // Scale glyph slightly down for maskable safe zone (centre 80 %)
  const k = maskable ? 0.78 : 1;
  const gx = (x - 16) / k + 16;
  const gy = (y - 16) / k + 16;
  let dGlyph = Infinity;
  for (let i = 0; i < GLYPH.length - 1; i++) {
    const [ax, ay] = GLYPH[i];
    const [bx, by] = GLYPH[i + 1];
    dGlyph = Math.min(dGlyph, distToSegment(gx, gy, ax, ay, bx, by));
  }
  const glyphA = (1 - smooth(STROKE_W / 2 - 0.12, STROKE_W / 2 + 0.12, dGlyph)) * k;
  r = lerp(r, 1, glyphA);
  gr = lerp(gr, 1, glyphA);
  b = lerp(b, 1, glyphA);

  return [r, gr, b, tileA];
}

function render(size, opts) {
  const SS = 3; // supersampling per axis
  const buf = Buffer.alloc(size * size * 4);
  const scale = 32 / size;
  for (let py = 0; py < size; py++) {
    for (let px = 0; px < size; px++) {
      let r = 0;
      let g = 0;
      let b = 0;
      let a = 0;
      for (let sy = 0; sy < SS; sy++) {
        for (let sx = 0; sx < SS; sx++) {
          const x = (px + (sx + 0.5) / SS) * scale;
          const y = (py + (sy + 0.5) / SS) * scale;
          const c = sample(x, y, opts);
          // Premultiply for correct edge blending.
          r += c[0] * c[3];
          g += c[1] * c[3];
          b += c[2] * c[3];
          a += c[3];
        }
      }
      const n = SS * SS;
      const alpha = a / n;
      const i = (py * size + px) * 4;
      buf[i] = Math.round(alpha > 0 ? clamp01(r / a) * 255 : 0);
      buf[i + 1] = Math.round(alpha > 0 ? clamp01(g / a) * 255 : 0);
      buf[i + 2] = Math.round(alpha > 0 ? clamp01(b / a) * 255 : 0);
      buf[i + 3] = Math.round(clamp01(alpha) * 255);
    }
  }
  return encodePng(size, size, buf);
}

const targets = [
  { file: 'icon-192.png', size: 192, maskable: false },
  { file: 'icon-512.png', size: 512, maskable: false },
  { file: 'icon-maskable-512.png', size: 512, maskable: true },
  { file: 'apple-touch-icon.png', size: 180, maskable: true },
];
for (const t of targets) {
  const png = render(t.size, { maskable: t.maskable });
  writeFileSync(join(outDir, t.file), png);
  console.log(`wrote icons/${t.file} (${t.size}×${t.size}, ${(png.length / 1024).toFixed(1)} KB)`);
}

const favicon = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#6b6ef0"/>
      <stop offset="1" stop-color="#3f3fb8"/>
    </linearGradient>
  </defs>
  <rect width="32" height="32" rx="9" fill="url(#g)"/>
  <path d="M8 16.5h2.2l1.6-5.2 2.6 9.6 2.2-7 1.4 2.6H24" fill="none" stroke="#fff" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"/>
</svg>
`;
writeFileSync(join(outDir, 'favicon.svg'), favicon);
console.log('wrote icons/favicon.svg');
