#!/usr/bin/env node
// Generates derived test media fixtures under tests/fixtures/generated/ (gitignored, reproducible):
//   - <clip>.pcm16.wav  16 kHz mono 16-bit PCM conversions of the FLEURS float WAV fixtures. Chromium's fake
//                       microphone (--use-file-for-fake-audio-capture) only accepts integer PCM WAV.
//   - long-fa.wav       fa-scientists.wav repeated 30x with short silences (~3.5 minutes) for checkpoint/cancel tests.
//   - video-fa.mp4      colour video + AAC audio (H.264 when the core can encode it) for the video path.
//   - video-fa.mkv      the same streams in Matroska, which always takes the FFmpeg fallback path.
//   - meeting-2tracks.mkv  two audio tracks (track 0: silence tagged "eng", track 1: Persian speech tagged "fas")
//                       for the audio-track picker.
//
// The audio fixtures are pure Node. Video fixtures are encoded with the app's own pinned ffmpeg.wasm core
// (public/ffmpeg/esm/ffmpeg-core.*) inside headless Chromium served by the preview server, so no system ffmpeg is
// needed. Usage: node scripts/make-fixtures.mjs [--only audio|long|video] [--force] [--base <url>]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const audioDir = path.join(root, 'tests/fixtures/audio');
const genDir = path.join(root, 'tests/fixtures/generated');
const argv = process.argv.slice(2);
const opt = (name, fallback) => {
  const i = argv.indexOf(name);
  return i >= 0 && argv[i + 1] ? argv[i + 1] : fallback;
};
const only = opt('--only', 'all');
const force = argv.includes('--force');
const base = opt('--base', process.env.E2E_BASE_URL ?? 'http://127.0.0.1:4173').replace(/\/+$/, '');
const want = (k) => only === 'all' || only === k;

const SOURCES = ['fa-scientists', 'fa-competition', 'en-satellite', 'en-islands'];
const LONG_COPIES = 30;
const LONG_GAP_SEC = 0.35;

// ---- WAV helpers ------------------------------------------------------------------------------------------------

/** Minimal RIFF/WAVE reader: PCM 16-bit or IEEE float32, any channel count; returns mono float32 samples. */
function decodeWav(buf, file) {
  if (buf.toString('ascii', 0, 4) !== 'RIFF' || buf.toString('ascii', 8, 12) !== 'WAVE') throw new Error(`${file}: not a WAV file`);
  let off = 12;
  let fmt = null;
  let data = null;
  while (off + 8 <= buf.length) {
    const id = buf.toString('ascii', off, off + 4);
    const size = buf.readUInt32LE(off + 4);
    const body = buf.subarray(off + 8, Math.min(buf.length, off + 8 + size));
    if (id === 'fmt ') {
      fmt = { format: body.readUInt16LE(0), channels: body.readUInt16LE(2), rate: body.readUInt32LE(4), bits: body.readUInt16LE(14) };
    } else if (id === 'data') {
      data = body;
    }
    off += 8 + size + (size % 2);
  }
  if (!fmt || !data) throw new Error(`${file}: missing fmt/data chunk`);
  const bytes = fmt.bits / 8;
  const frames = Math.floor(data.length / (bytes * fmt.channels));
  const out = new Float32Array(frames);
  const dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
  for (let i = 0; i < frames; i++) {
    let acc = 0;
    for (let c = 0; c < fmt.channels; c++) {
      const o = (i * fmt.channels + c) * bytes;
      if (fmt.format === 3 && fmt.bits === 32) acc += dv.getFloat32(o, true);
      else if (fmt.format === 1 && fmt.bits === 16) acc += dv.getInt16(o, true) / 32768;
      else if (fmt.format === 1 && fmt.bits === 24) acc += dv.getIntLE(o, 3) / 8388608;
      else if (fmt.format === 1 && fmt.bits === 8) acc += (dv.getUint8(o) - 128) / 128;
      else throw new Error(`${file}: unsupported WAV format ${fmt.format}/${fmt.bits}-bit`);
    }
    out[i] = acc / fmt.channels;
  }
  return { ...fmt, samples: out };
}

/** Encode mono samples (float32 in -1..1, or already-quantized int16) as a 16-bit PCM RIFF/WAVE file. */
function encodeWavPcm16(samples, rate) {
  const int16 = samples instanceof Int16Array ? samples : Int16Array.from(samples, (v) => Math.max(-32768, Math.min(32767, Math.round(v * 32767))));
  const dataBytes = int16.length * 2;
  const buf = Buffer.alloc(44 + dataBytes);
  buf.write('RIFF', 0, 'ascii');
  buf.writeUInt32LE(36 + dataBytes, 4);
  buf.write('WAVE', 8, 'ascii');
  buf.write('fmt ', 12, 'ascii');
  buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(1, 20); // PCM
  buf.writeUInt16LE(1, 22); // mono
  buf.writeUInt32LE(rate, 24);
  buf.writeUInt32LE(rate * 2, 28);
  buf.writeUInt16LE(2, 32);
  buf.writeUInt16LE(16, 34);
  buf.write('data', 36, 'ascii');
  buf.writeUInt32LE(dataBytes, 40);
  Buffer.from(int16.buffer, int16.byteOffset, dataBytes).copy(buf, 44);
  return buf;
}

function pcm16Samples(wavBuf) {
  // Samples of a file produced by encodeWavPcm16 (44-byte header, no extra chunks).
  const n = (wavBuf.length - 44) / 2;
  const out = new Int16Array(n);
  for (let i = 0; i < n; i++) out[i] = wavBuf.readInt16LE(44 + i * 2);
  return out;
}

function writeFixture(file, bytes, label) {
  const exists = fs.existsSync(file) && fs.statSync(file).size > 0;
  if (exists && !force) {
    console.log(`  ok   ${label} (${(fs.statSync(file).size / 1024).toFixed(0)} KB, exists)`);
    return;
  }
  fs.writeFileSync(file, bytes);
  console.log(`  made ${label} (${(bytes.length / 1024).toFixed(0)} KB)`);
}

// ---- audio + long-form fixtures (Node only) ---------------------------------------------------------------------

fs.mkdirSync(genDir, { recursive: true });
const pcm = {};
for (const name of SOURCES) {
  const src = path.join(audioDir, `${name}.wav`);
  const wav = decodeWav(fs.readFileSync(src), src);
  if (wav.rate !== 16000 || wav.format !== 3 || wav.bits !== 32) {
    console.warn(`  note ${name}.wav is ${wav.rate} Hz format ${wav.format}/${wav.bits}-bit (expected FLEURS 16 kHz float32)`);
  }
  pcm[name] = encodeWavPcm16(wav.samples, wav.rate);
  writeFixture(path.join(genDir, `${name}.pcm16.wav`), pcm[name], `${name}.pcm16.wav`);
}

if (want('long')) {
  const one = pcm16Samples(pcm['fa-scientists']);
  const gap = new Int16Array(Math.round(LONG_GAP_SEC * 16000));
  const total = LONG_COPIES * (one.length + gap.length);
  const all = new Int16Array(total);
  for (let i = 0; i < LONG_COPIES; i++) all.set(one, i * (one.length + gap.length));
  writeFixture(path.join(genDir, 'long-fa.wav'), encodeWavPcm16(all, 16000), `long-fa.wav (${(total / 16000).toFixed(1)} s)`);
}

// ---- video fixtures (bundled ffmpeg.wasm core in headless Chromium) -----------------------------------------------

async function synthesizeVideo() {
  const { chromium } = await import('playwright');
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage();
    page.on('pageerror', (e) => console.error('[fixtures page]', e.message));
    const res = await page.goto(`${base}/`, { waitUntil: 'domcontentloaded', timeout: 30000 });
    if (!res || !res.ok()) throw new Error(`preview server at ${base} is not reachable (start it with "npm run preview")`);
    const out = await page.evaluate(async (speechB64) => {
      const coreURL = new URL('/ffmpeg/esm/ffmpeg-core.js', location.origin).href;
      const wasmURL = new URL('/ffmpeg/esm/ffmpeg-core.wasm', location.origin).href;
      const workerURL = new URL('/ffmpeg/esm/ffmpeg-core.worker.js', location.origin).href;
      const mod = await import(/* @vite-ignore */ coreURL);
      const factory = mod.default ?? globalThis.createFFmpegCore;
      if (!factory) throw new Error('ffmpeg core module has no default export');
      const ff = await factory({ mainScriptUrlOrBlob: `${coreURL}#${btoa(JSON.stringify({ wasmURL, workerURL }))}` });
      const logs = [];
      ff.setLogger((d) => {
        if (d && d.message) logs.push(d.message);
      });
      const exec = (args) => {
        ff.exec(...args);
        const rc = ff.ret;
        ff.reset();
        return rc;
      };
      const fromB64 = (b64) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
      const toB64 = (u8) => {
        let s = '';
        for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
        return btoa(s);
      };
      ff.FS.writeFile('speech.wav', fromB64(speechB64));

      // Video codec: prefer H.264; fall back to MPEG-4 Part 2 when the core lacks libx264.
      let video = ['-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p'];
      let videoCodec = 'libx264';
      const tryVideo = (container) => {
        const name = `video.${container}`;
        try {
          ff.FS.unlink(name);
        } catch {
          /* not there yet */
        }
        return exec([
          '-hide_banner', '-loglevel', 'error', '-y',
          '-f', 'lavfi', '-i', 'color=c=0x1d4ed8:s=320x180:r=10:d=6.6',
          '-i', 'speech.wav',
          '-shortest', ...video, '-c:a', 'aac', '-b:a', '64k', '-ar', '16000', '-ac', '1',
          name,
        ]);
      };
      if (tryVideo('mp4') !== 0) {
        video = ['-c:v', 'mpeg4', '-q:v', '6'];
        videoCodec = 'mpeg4';
        if (tryVideo('mp4') !== 0) return { error: 'could not encode video-fa.mp4', logs: logs.slice(-25) };
      }
      const mp4 = ff.FS.readFile('video.mp4');
      if (tryVideo('mkv') !== 0) return { error: 'could not encode video-fa.mkv', logs: logs.slice(-25) };
      const mkv = ff.FS.readFile('video.mkv');

      // Two-track MKV: track 0 is silence (tagged eng, the default), track 1 is the Persian speech.
      const rcTwo = exec([
        '-hide_banner', '-loglevel', 'error', '-y',
        '-f', 'lavfi', '-t', '6.6', '-i', 'anullsrc=r=16000:cl=mono',
        '-i', 'speech.wav',
        '-map', '0:a', '-map', '1:a', '-t', '6.6',
        '-c:a', 'aac', '-b:a', '64k', '-ar', '16000', '-ac', '1',
        '-metadata:s:a:0', 'language=eng', '-metadata:s:a:1', 'language=fas',
        'meeting.mkv',
      ]);
      if (rcTwo !== 0) return { error: 'could not encode meeting-2tracks.mkv', logs: logs.slice(-25) };
      const meeting = ff.FS.readFile('meeting.mkv');
      return {
        videoCodec,
        mp4: toB64(mp4),
        mkv: toB64(mkv),
        meeting: toB64(meeting),
      };
    }, pcm['fa-scientists'].toString('base64'));
    if (out.error) throw new Error(`${out.error}\n${(out.logs || []).join('\n')}`);
    console.log(`  ffmpeg.wasm video codec: ${out.videoCodec}`);
    writeFixture(path.join(genDir, 'video-fa.mp4'), Buffer.from(out.mp4, 'base64'), 'video-fa.mp4');
    writeFixture(path.join(genDir, 'video-fa.mkv'), Buffer.from(out.mkv, 'base64'), 'video-fa.mkv');
    writeFixture(path.join(genDir, 'meeting-2tracks.mkv'), Buffer.from(out.meeting, 'base64'), 'meeting-2tracks.mkv');
  } finally {
    await browser.close();
  }
}

if (want('video')) {
  try {
    await synthesizeVideo();
  } catch (err) {
    console.error('Video fixture generation failed:', err instanceof Error ? err.message : err);
    process.exitCode = 1;
  }
}
console.log('fixtures ready in', path.relative(root, genDir));
