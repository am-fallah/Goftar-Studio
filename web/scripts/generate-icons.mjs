// Generates the PWA / favicon / app icon assets in public/icons from code (no image libraries needed).
// Goftar Studio 2.0 "Graphite" identity: a machined graphite tile with a six-stroke speech waveform and
// one signal-blue centre stroke. Pure Node, 3×3 supersampling, zlib PNG writer.
// Run: node scripts/generate-icons.mjs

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
    raw[y * (stride + 1)] = 0;
    rgba.copy(raw, y * (stride + 1) + 1, y * stride, (y + 1) * stride);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 6;
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(raw, { level: 9 })), chunk('IEND', Buffer.alloc(0))]);
}

// ---- Vector rasterisation (32-unit design grid) -----------------------------------------------------------------

const clamp01 = (v) => Math.max(0, Math.min(1, v));
const lerp = (a, b, t) => a + (b - a) * t;
const smooth = (edge0, edge1, x) => {
  const t = clamp01((x - edge0) / (edge1 - edge0));
  return t * t * (3 - 2 * t);
};

// Kept in sync with <Logo/> in src/components/Icons.tsx.
const STROKES = [
  { x: 6.6, top: 16, bottom: 16, accent: false },
  { x: 10.3, top: 13.4, bottom: 18.6, accent: false },
  { x: 14.0, top: 9.4, bottom: 22.6, accent: true },
  { x: 17.7, top: 11.8, bottom: 20.2, accent: false },
  { x: 21.4, top: 14.1, bottom: 17.9, accent: false },
  { x: 25.1, top: 15.3, bottom: 16.7, accent: false },
];
const STROKE_W = 2.3;

function distToSegment(px, py, ax, ay, bx, by) {
  const dx = bx - ax;
  const dy = by - ay;
  const len2 = dx * dx + dy * dy || 1;
  const t = clamp01(((px - ax) * dx + (py - ay) * dy) / len2);
  return Math.hypot(px - (ax + dx * t), py - (ay + dy * t));
}

function roundedRectSdf(px, py, cx, cy, half, r) {
  const qx = Math.abs(px - cx) - half + r;
  const qy = Math.abs(py - cy) - half + r;
  return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
}

/** Sample one point in 32-unit space → premultiplied-ish [r,g,b,a] in 0..1. */
function sample(x, y, { maskable, macos = false }) {
  // For the macOS concept the tile is inset inside a transparent canvas, like a Big Sur app icon.
  const kTile = macos ? 0.82 : 1;
  const tx = (x - 16) / kTile + 16;
  const ty = (y - 16) / kTile + 16;
  const radius = maskable ? 0 : 7.2;
  const half = maskable ? 16 : 15.4;
  const dTile = roundedRectSdf(tx, ty, 16, 16, half, radius);
  const tileA = 1 - smooth(-0.06, 0.06, dTile);

  // Graphite tile #1C1C20, with a hairline machined edge.
  let r = 0x1c / 255;
  let g = 0x1c / 255;
  let b = 0x20 / 255;
  const edge = smooth(14.0, 15.4, Math.max(Math.abs(tx - 16), Math.abs(ty - 16)));
  const edgeA = (maskable ? 0 : edge) * 0.22;
  r = lerp(r, 1, edgeA);
  g = lerp(g, 1, edgeA);
  b = lerp(b, 1, edgeA);

  // A restrained soft top light (not a gradient fill): a single diagonal sheen at very low alpha.
  const sheen = clamp01(1 - (tx * 0.55 + ty) / 27) * 0.055;
  r = lerp(r, 1, sheen);
  g = lerp(g, 1, sheen);
  b = lerp(b, 1, sheen);

  // Waveform strokes, scaled inside maskable safe zone.
  const kGlyph = maskable ? 0.76 : 1;
  const gx = (x - 16) / kGlyph + 16;
  const gy = (y - 16) / kGlyph + 16;
  for (const s of STROKES) {
    const rad = STROKE_W / 2;
    // Exact capsule SDF: distance to the vertical spine segment, minus radius.
    const cy = Math.max(s.top + rad, Math.min(s.bottom - rad, gy));
    const dCap = Math.hypot(gx - s.x, gy - cy) - rad;
    const strokeA = 1 - smooth(-0.1, 0.1, dCap);
    const sr = s.accent ? 0x5e / 255 : 0xf4 / 255;
    const sg = s.accent ? 0x9b / 255 : 0xf4 / 255;
    const sb = s.accent ? 0xff / 255 : 0xf5 / 255;
    r = lerp(r, sr, strokeA);
    g = lerp(g, sg, strokeA);
    b = lerp(b, sb, strokeA);
  }

  return [r, g, b, tileA];
}

function render(size, opts) {
  const SS = 3;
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
  { file: 'macos-icon-1024.png', size: 1024, maskable: false, macos: true },
];
for (const t of targets) {
  const png = render(t.size, { maskable: t.maskable, macos: t.macos });
  writeFileSync(join(outDir, t.file), png);
  console.log(`wrote icons/${t.file} (${t.size}×${t.size}, ${(png.length / 1024).toFixed(1)} KB)`);
}

const favicon = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
  <rect x="0.75" y="0.75" width="30.5" height="30.5" rx="8.25" fill="#1C1C20"/>
  <rect x="0.75" y="0.75" width="30.5" height="30.5" rx="8.25" fill="none" stroke="#FFFFFF" stroke-opacity="0.16" stroke-width="1.2"/>
  <g fill="none" stroke-linecap="round" stroke-width="2.3">
    <path d="M6.6 16v0" stroke="#F4F4F5"/>
    <path d="M10.3 13.4v5.2" stroke="#F4F4F5"/>
    <path d="M14 9.4v13.2" stroke="#5E9BFF"/>
    <path d="M17.7 11.8v8.4" stroke="#F4F4F5"/>
    <path d="M21.4 14.1v3.8" stroke="#F4F4F5"/>
    <path d="M25.1 15.3v1.4" stroke="#F4F4F5"/>
  </g>
</svg>
`;
writeFileSync(join(outDir, 'favicon.svg'), favicon);
console.log('wrote icons/favicon.svg');
