#!/usr/bin/env node
// Reproducible accuracy / speed benchmark of the real TinyASR WebAssembly engine in Node (single thread).
//
// It loads the exact runtime build and language packs that the app ships (public/runtime/tinyasr-relaxed.wasm,
// public/models/<pack>.tzf.gz, silero_vad.onnx.gz, tinypar.tpar.gz) and runs the same file API path the ASR worker
// uses (tinyasr_file_new → 80 000-sample pushes → tinyasr_file_finish), for each quality mode of the app:
//   fast = beam 1, balanced = beam 2, accurate = beam 4.
//
// Corpus layout (one directory per language, each with manifest.json produced when the FLEURS dev clips were
// extracted; see docs/benchmarks.md for how the corpus was obtained):
//   <corpus>/fleurs_fa/manifest.json + *.wav     (Google FLEURS fa_ir dev, 14 clips)
//   <corpus>/fleurs_en/manifest.json + *.wav     (Google FLEURS en_us dev, 14 clips)
// manifest.json: { items: [{ file, raw, text, samples, ... }] } — `raw` is the FLEURS transcription with punctuation.
//
// Metrics
//   WER  word error rate after normalisation: edits / reference words (corpus-level, i.e. summed over clips)
//   CER  character error rate after normalisation with whitespace removed: edits / reference characters
//   RTF  real-time factor = inference seconds / audio seconds (lower is faster; 0.05× = 20× real time)
//   TTFR time to first result: ms from the first audio push to the first recognised piece of a file
//   memory: WebAssembly linear memory high-water mark and Node RSS (model loaded vs. after the corpus)
//   TinyLID top-1 accuracy per language on the same clips
//
// Text normalisation (applied identically to hypothesis and reference before scoring; documented in docs/benchmarks.md):
//   1. Unicode NFKC then NFC
//   2. remove diacritics/harakat (U+064B–U+065F, U+0670, U+06D6–U+06ED) and tatweel (U+0640)
//   3. remove zero-width / bidi control characters (ZWNJ U+200C, ZWJ, LRM/RLM, isolates, BOM)
//   4. Persian: Arabic Yeh (ي U+064A, ى U+0649) → ی (U+06CC), Arabic Kaf (ك U+0643) → ک (U+06A9),
//      Arabic Teh Marbuta (ة) → ه, Alef variants (أ إ آ ٱ) → ا
//   5. lowercase (affects English)
//   6. every character that is not a Unicode letter, number or whitespace → space; collapse whitespace
//
// Usage:
//   node scripts/bench-native.mjs --corpus <dir> [--langs fa,en] [--beams 1,2,4] [--out bench/results/native.json]
//                                 [--md bench/results/native.md] [--clips N]
// Exit code 0 on success; 1 on usage / missing corpus errors. No network access is performed.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { performance } from 'node:perf_hooks';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');

// ---- CLI ------------------------------------------------------------------------------------------------------------

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) continue;
    const key = a.slice(2);
    const next = argv[i + 1];
    if (next === undefined || next.startsWith('--')) out[key] = true;
    else {
      out[key] = next;
      i++;
    }
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
if (args.help) {
  console.log('Usage: node scripts/bench-native.mjs --corpus <dir> [--langs fa,en] [--beams 1,2,4] [--out file.json] [--md file.md] [--clips N]');
  process.exit(0);
}
const corpusDir = args.corpus ? path.resolve(String(args.corpus)) : null;
if (!corpusDir || !fs.existsSync(corpusDir)) {
  console.error('Missing --corpus <dir> (the directory that contains fleurs_fa/ and fleurs_en/ with manifest.json).');
  console.error('See docs/benchmarks.md for how to obtain the FLEURS dev clips.');
  process.exit(1);
}

const RUNTIME_DIR = path.join(ROOT, 'public/runtime');
const MODELS_DIR = path.join(ROOT, 'public/models');
const WASM_FILE = args.wasm ? path.resolve(String(args.wasm)) : path.join(RUNTIME_DIR, 'tinyasr-relaxed.wasm');
const TARGET_LANGS = String(args.langs || 'fa,en')
  .split(',')
  .map((s) => s.trim())
  .filter(Boolean);
const BEAMS = String(args.beams || '1,2,4')
  .split(',')
  .map((s) => Number(s.trim()))
  .filter((n) => Number.isFinite(n) && n > 0);
const MAX_CLIPS = args.clips ? Number(args.clips) : Infinity;
const CHUNK_SAMPLES = 80_000; // 5 s at 16 kHz — same push size as the app's ASR worker
const QUALITY = { 1: 'fast', 2: 'balanced', 4: 'accurate' };

// Language code → language pack (and the language code passed to tinyasr_file_new).
const LANG_CONFIG = {
  fa: { pack: 'fa.tzf.gz', lang: 'fa', label: 'Persian (fa_ir)', dir: 'fleurs_fa' },
  en: { pack: 'en-ru-uk.tzf.gz', lang: 'en', label: 'English (en_us)', dir: 'fleurs_en' },
};

// ---- audio -----------------------------------------------------------------------------------------------------------

function gunzip(p) {
  const b = fs.readFileSync(p);
  return b[0] === 0x1f && b[1] === 0x8b ? zlib.gunzipSync(b) : b;
}

function readWav(buf) {
  if (buf.toString('ascii', 0, 4) !== 'RIFF') throw new Error('not RIFF');
  let off = 12;
  let fmt = null;
  let data = null;
  while (off + 8 <= buf.length) {
    const id = buf.toString('ascii', off, off + 4);
    const size = buf.readUInt32LE(off + 4);
    if (id === 'fmt ') fmt = { format: buf.readUInt16LE(off + 8), ch: buf.readUInt16LE(off + 10), sr: buf.readUInt32LE(off + 12), bits: buf.readUInt16LE(off + 22) };
    if (id === 'data') {
      data = buf.subarray(off + 8, Math.min(buf.length, off + 8 + size));
      break;
    }
    off += 8 + size + (size % 2);
  }
  if (!fmt || !data) throw new Error('missing fmt/data chunk');
  const { ch, sr, bits, format } = fmt;
  const bytes = bits / 8;
  const n = Math.floor(data.length / (bytes * ch));
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    let v = 0;
    for (let c = 0; c < ch; c++) {
      const o = (i * ch + c) * bytes;
      v += format === 3 ? data.readFloatLE(o) : bits === 16 ? data.readInt16LE(o) / 32768 : bits === 24 ? data.readIntLE(o, 3) / 8388608 : (data[o] - 128) / 128;
    }
    out[i] = v / ch;
  }
  return { pcm: out, sr, ch, bits, format };
}

// ---- normalisation & error rates -----------------------------------------------------------------------------------

const ARABIC_TO_PERSIAN = new Map([
  ['\u064A', '\u06CC'], // Arabic Yeh → Persian Yeh
  ['\u0649', '\u06CC'], // Alef Maksura → Persian Yeh
  ['\u0643', '\u06A9'], // Arabic Kaf → Persian Keheh
  ['\u0629', '\u0647'], // Teh Marbuta → Heh
  ['\u0623', '\u0627'], // Alef with Hamza above → Alef
  ['\u0625', '\u0627'], // Alef with Hamza below → Alef
  ['\u0622', '\u0627'], // Alef with Madda → Alef
  ['\u0671', '\u0627'], // Alef Wasla → Alef
]);

/**
 * Normalise text for scoring. `lang` enables the Persian letter folding for fa (and Arabic-script outputs).
 * Steps are numbered as in the header of this file / docs/benchmarks.md.
 */
export function normalizeForScoring(text, lang) {
  let s = text.normalize('NFKC').normalize('NFC'); // 1
  s = s.replace(/[\u064B-\u065F\u0670\u06D6-\u06ED\u0640]/g, ''); // 2
  s = s.replace(/[\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/g, ''); // 3
  if (lang === 'fa') {
    let out = '';
    for (const ch of s) out += ARABIC_TO_PERSIAN.get(ch) ?? ch;
    s = out; // 4
  }
  s = s.toLowerCase(); // 5
  s = s.replace(/[^\p{L}\p{N}\s]/gu, ' '); // 6
  return s.replace(/\s+/g, ' ').trim();
}

/** Levenshtein distance between two token arrays. */
export function tokenDistance(ref, hyp) {
  const m = ref.length;
  const n = hyp.length;
  if (m === 0) return n;
  if (n === 0) return m;
  let prev = new Array(n + 1);
  let cur = new Array(n + 1);
  for (let j = 0; j <= n; j++) prev[j] = j;
  for (let i = 1; i <= m; i++) {
    cur[0] = i;
    for (let j = 1; j <= n; j++) {
      const cost = ref[i - 1] === hyp[j - 1] ? 0 : 1;
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost);
    }
    [prev, cur] = [cur, prev];
  }
  return prev[n];
}

/** Word / character edit counts plus reference sizes for one clip. CER is computed on whitespace-free strings. */
export function scoreClip(refText, hypText, lang) {
  const ref = normalizeForScoring(refText, lang);
  const hyp = normalizeForScoring(hypText, lang);
  const refWords = ref.split(' ').filter(Boolean);
  const hypWords = hyp.split(' ').filter(Boolean);
  const wordEdits = tokenDistance(refWords, hypWords);
  const refChars = [...ref.replace(/ /g, '')];
  const hypChars = [...hyp.replace(/ /g, '')];
  const charEdits = tokenDistance(refChars, hypChars);
  return { refWords: refWords.length, wordEdits, refChars: refChars.length, charEdits, refNorm: ref, hypNorm: hyp };
}

function median(values) {
  if (!values.length) return 0;
  const s = [...values].sort((a, b) => a - b);
  const mid = Math.floor(s.length / 2);
  return s.length % 2 ? s[mid] : (s[mid - 1] + s[mid]) / 2;
}

// ---- engine ----------------------------------------------------------------------------------------------------------

function sha256File(p) {
  return crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
}

function loadEngine(packFile) {
  const wasmBytes = fs.readFileSync(WASM_FILE);
  const exp = new WebAssembly.Instance(new WebAssembly.Module(wasmBytes), { env: { now: () => performance.now() / 1000 } }).exports;
  const t0 = performance.now();
  const asr = gunzip(path.join(MODELS_DIR, packFile));
  const vad = gunzip(path.join(MODELS_DIR, 'silero_vad.onnx.gz'));
  const para = gunzip(path.join(MODELS_DIR, 'tinypar.tpar.gz'));
  const put = (b) => {
    const p = exp.tinyasr_alloc(b.length);
    new Uint8Array(exp.memory.buffer, p, b.length).set(b);
    return [p, b.length];
  };
  const free = ([p, n]) => exp.tinyasr_dealloc(p, n);
  const dec = new TextDecoder();
  const str = (p) => {
    if (!p) return null;
    const m = new Uint8Array(exp.memory.buffer);
    let e = p;
    while (m[e]) e++;
    return dec.decode(m.slice(p, e));
  };
  const errBuf = exp.tinyasr_alloc(512);
  const a = put(asr);
  const v = put(vad);
  const models = exp.tinyasr_load(a[0], a[1], v[0], v[1], errBuf, 512);
  free(a);
  free(v);
  if (!models) throw new Error('tinyasr_load failed: ' + str(errBuf));
  const pb = put(para);
  const paraOk = exp.tinyasr_set_para(models, pb[0], pb[1], errBuf, 512);
  free(pb);
  const loadMs = performance.now() - t0;
  const langs = Array.from({ length: exp.tinyasr_lang_count(models) }, (_, i) => str(exp.tinyasr_lang(models, i)));
  const version = exp.tinyasr_version();
  const chunkMs = exp.tinyasr_chunk_ms(models);

  /** Run the file API on one 16 kHz mono Float32Array. Returns pieces, text, timings. */
  function transcribe(pcm, lang, beam) {
    const cLang = put(new TextEncoder().encode(lang + '\0'));
    const f = exp.tinyasr_file_new(models, cLang[0], beam, errBuf, 512);
    free(cLang);
    if (!f) throw new Error('tinyasr_file_new failed: ' + str(errBuf));
    const t1 = performance.now();
    const pieces = [];
    let firstResultMs = null;
    const drain = () => {
      for (let r; (r = exp.tinyasr_file_next(f)); ) {
        const arr = JSON.parse(str(r));
        pieces.push(...arr);
      }
    };
    let pushedSamples = 0;
    for (let off = 0; off < pcm.length; off += CHUNK_SAMPLES) {
      const ch = pcm.subarray(off, Math.min(off + CHUNK_SAMPLES, pcm.length));
      const p = exp.tinyasr_alloc(ch.length * 4);
      new Float32Array(exp.memory.buffer, p, ch.length).set(ch);
      exp.tinyasr_file_push(f, p, ch.length);
      exp.tinyasr_dealloc(p, ch.length * 4);
      pushedSamples += ch.length;
      const before = pieces.length;
      drain();
      if (firstResultMs === null && pieces.length > before && pushedSamples > 0) firstResultMs = performance.now() - t1;
    }
    exp.tinyasr_file_finish(f);
    drain();
    const ms = performance.now() - t1;
    const langOut = str(exp.tinyasr_file_lang(f));
    exp.tinyasr_file_free(f);
    const text = pieces.map((p) => p.text).join(' ');
    return { pieces, text, ms, firstResultMs: firstResultMs ?? ms, langOut };
  }

  /** TinyLID top-1 detection for one clip. Returns { lang, p } or null when no language is recognised. */
  function detectLid(pcm, candidates) {
    const lidBytes = gunzip(path.join(MODELS_DIR, 'tinylid.bin.gz'));
    const lp = exp.tinylid_alloc(lidBytes.length);
    new Uint8Array(exp.memory.buffer, lp, lidBytes.length).set(lidBytes);
    const lid = exp.tinylid_load(lp, lidBytes.length);
    exp.tinylid_dealloc(lp, lidBytes.length);
    if (!lid) return null;
    const vp = exp.tinylid_alloc(vad.length);
    new Uint8Array(exp.memory.buffer, vp, vad.length).set(vad);
    exp.tinylid_set_vad(lid, vp, vad.length);
    exp.tinylid_dealloc(vp, vad.length);
    const sp = exp.tinylid_alloc(pcm.length * 4);
    const spOut = exp.tinylid_alloc(pcm.length * 4);
    new Float32Array(exp.memory.buffer, sp, pcm.length).set(pcm);
    const speechN = Number(exp.tinylid_speech(lid, sp, pcm.length, spOut));
    const langBuf = exp.tinylid_alloc(32);
    const pOut = exp.tinylid_alloc(4);
    let res = null;
    if (speechN > 0) {
      const rc = exp.tinylid_detect(lid, spOut, speechN, candidates, langBuf, 32, pOut);
      const prob = new Float32Array(exp.memory.buffer, pOut, 1)[0];
      if (rc >= 0 || rc === 0) {
        const code = str(langBuf);
        if (code) res = { lang: code, p: prob };
      }
    }
    exp.tinylid_dealloc(sp, pcm.length * 4);
    exp.tinylid_dealloc(spOut, pcm.length * 4);
    exp.tinylid_dealloc(langBuf, 32);
    exp.tinylid_dealloc(pOut, 4);
    return res;
  }

  return { exp, models, version, chunkMs, langs, loadMs, paraOk, transcribe, detectLid, rssAfterLoad: process.memoryUsage().rss, wasmAfterLoad: exp.memory.buffer.byteLength };
}

// ---- run -------------------------------------------------------------------------------------------------------------

const meta = {
  date: new Date().toISOString(),
  node: process.version,
  platform: `${process.platform}-${process.arch}`,
  cpu: (os.cpus()[0]?.model || 'unknown').trim(),
  cores: os.cpus().length,
  wasm: path.relative(ROOT, WASM_FILE),
  wasmSha256: sha256File(WASM_FILE),
  threads: 1,
  chunkSamples: CHUNK_SAMPLES,
  normalization: 'NFKC+NFC; strip harakat/tatweel; strip ZWJ/ZWNJ/bidi marks; fa: Arabic Yeh/Kaf/Teh Marbuta/Alef → Persian; lowercase; non letter/number → space; collapse whitespace. CER ignores whitespace.',
};

const report = { meta, languages: {} };

for (const lang of TARGET_LANGS) {
  const cfg = LANG_CONFIG[lang];
  if (!cfg) {
    console.error(`No benchmark configuration for language "${lang}" (supported: ${Object.keys(LANG_CONFIG).join(', ')}).`);
    process.exit(1);
  }
  const dir = path.join(corpusDir, cfg.dir);
  const manifestPath = path.join(dir, 'manifest.json');
  if (!fs.existsSync(manifestPath)) {
    console.error(`Missing ${manifestPath}`);
    process.exit(1);
  }
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const items = manifest.items.slice(0, MAX_CLIPS);
  const clips = items.map((it) => {
    const wav = readWav(fs.readFileSync(path.join(dir, it.file)));
    if (wav.sr !== 16000 || wav.ch !== 1) throw new Error(`${it.file}: expected 16 kHz mono, got ${wav.sr} Hz / ${wav.ch} ch`);
    return { file: it.file, pcm: wav.pcm, duration: wav.pcm.length / 16000, ref: it.raw };
  });
  const totalAudio = clips.reduce((n, c) => n + c.duration, 0);

  process.stdout.write(`\n=== ${cfg.label} — pack ${cfg.pack} (${clips.length} clips, ${totalAudio.toFixed(1)} s audio) ===\n`);
  const engine = loadEngine(cfg.pack);
  const rssBase = engine.rssAfterLoad;
  console.log(`runtime: tinyasr_version=${engine.version} chunk_ms=${engine.chunkMs} para=${engine.paraOk} langs=${engine.langs.join(',')}`);
  console.log(`model load: ${engine.loadMs.toFixed(0)} ms · RSS after load ${(rssBase / 1048576).toFixed(0)} MiB · wasm memory ${(engine.wasmAfterLoad / 1048576).toFixed(0)} MiB`);

  const langReport = {
    label: cfg.label,
    pack: cfg.pack,
    packSha256: sha256File(path.join(MODELS_DIR, cfg.pack)),
    langCode: cfg.lang,
    clips: clips.length,
    audioSec: totalAudio,
    tinyasrVersion: engine.version,
    chunkMs: engine.chunkMs,
    modelLoadMs: engine.loadMs,
    rssAfterLoadMib: rssBase / 1048576,
    wasmAfterLoadMib: engine.wasmAfterLoad / 1048576,
    beams: {},
  };

  // TinyLID top-1 accuracy (first beam only).
  let lidCorrect = 0;
  for (const c of clips) {
    const d = engine.detectLid(c.pcm, 'fa,en,ar,fr,de,es,ru,tr,zh,ja');
    if (d && d.lang === lang) lidCorrect++;
  }
  langReport.lidTop1 = { correct: lidCorrect, total: clips.length, accuracy: lidCorrect / clips.length };
  console.log(`TinyLID top-1 (candidates fa,en,ar,fr,de,es,ru,tr,zh,ja): ${lidCorrect}/${clips.length} = ${(100 * lidCorrect / clips.length).toFixed(1)}%`);

  for (const beam of BEAMS) {
    const rows = [];
    let peakWasm = engine.exp.memory.buffer.byteLength;
    let peakRss = process.memoryUsage().rss;
    for (const c of clips) {
      const r = engine.transcribe(c.pcm, cfg.lang, beam);
      const s = scoreClip(c.ref, r.text, lang);
      peakWasm = Math.max(peakWasm, engine.exp.memory.buffer.byteLength);
      peakRss = Math.max(peakRss, process.memoryUsage().rss);
      rows.push({
        file: c.file,
        audioSec: c.duration,
        ms: r.ms,
        rtf: r.ms / 1000 / c.duration,
        ttfrMs: r.firstResultMs,
        langOut: r.langOut,
        ...s,
      });
    }
    const words = rows.reduce((n, r) => n + r.refWords, 0);
    const wordEdits = rows.reduce((n, r) => n + r.wordEdits, 0);
    const chars = rows.reduce((n, r) => n + r.refChars, 0);
    const charEdits = rows.reduce((n, r) => n + r.charEdits, 0);
    const totalMs = rows.reduce((n, r) => n + r.ms, 0);
    const agg = {
      quality: QUALITY[beam] || `beam${beam}`,
      beam,
      wer: wordEdits / words,
      cer: charEdits / chars,
      wordEdits,
      refWords: words,
      charEdits,
      refChars: chars,
      totalInferMs: totalMs,
      rtf: totalMs / 1000 / totalAudio,
      meanClipRtf: rows.reduce((n, r) => n + r.rtf, 0) / rows.length,
      medianClipRtf: median(rows.map((r) => r.rtf)),
      meanTtfrMs: rows.reduce((n, r) => n + r.ttfrMs, 0) / rows.length,
      medianTtfrMs: median(rows.map((r) => r.ttfrMs)),
      wasmPeakMib: peakWasm / 1048576,
      rssPeakMib: peakRss / 1048576,
      clips: rows,
    };
    langReport.beams[String(beam)] = agg;
    console.log(
      `beam ${beam} (${agg.quality.padEnd(8)}): WER ${(100 * agg.wer).toFixed(2)}%  CER ${(100 * agg.cer).toFixed(2)}%  RTF ${agg.rtf.toFixed(3)}× (mean clip ${agg.meanClipRtf.toFixed(3)}×, median ${agg.medianClipRtf.toFixed(3)}×)  TTFR mean ${agg.meanTtfrMs.toFixed(0)} ms  wasm peak ${agg.wasmPeakMib.toFixed(0)} MiB  RSS peak ${agg.rssPeakMib.toFixed(0)} MiB  [${wordEdits}/${words} words, ${charEdits}/${chars} chars]`,
    );
  }
  report.languages[lang] = langReport;
}

// ---- outputs ---------------------------------------------------------------------------------------------------------

if (args.out) {
  const outPath = path.resolve(String(args.out));
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, JSON.stringify(report, null, 2));
  console.log(`\nJSON written to ${path.relative(process.cwd(), outPath)}`);
}

if (args.md) {
  const mdPath = path.resolve(String(args.md));
  fs.mkdirSync(path.dirname(mdPath), { recursive: true });
  const lines = [];
  lines.push(`Benchmark run ${report.meta.date} · Node ${report.meta.node} · ${report.meta.platform} · ${report.meta.cpu} · ${report.meta.wasm} (sha256 ${report.meta.wasmSha256.slice(0, 16)}…) · single thread`);
  lines.push('');
  for (const [lang, lr] of Object.entries(report.languages)) {
    lines.push(`### ${lr.label} — pack \`${lr.pack}\` (${lr.clips} clips, ${lr.audioSec.toFixed(1)} s)`);
    lines.push('');
    lines.push('| Quality | Beam | WER | CER | RTF (corpus) | RTF median clip | TTFR mean | wasm peak | RSS peak |');
    lines.push('|---|---:|---:|---:|---:|---:|---:|---:|---:|');
    for (const b of Object.values(lr.beams)) {
      lines.push(
        `| ${b.quality} | ${b.beam} | ${(100 * b.wer).toFixed(2)}% | ${(100 * b.cer).toFixed(2)}% | ${b.rtf.toFixed(3)}× | ${b.medianClipRtf.toFixed(3)}× | ${b.meanTtfrMs.toFixed(0)} ms | ${b.wasmPeakMib.toFixed(0)} MiB | ${b.rssPeakMib.toFixed(0)} MiB |`,
      );
    }
    lines.push('');
    lines.push(`Model load ${lr.modelLoadMs.toFixed(0)} ms · RSS after load ${lr.rssAfterLoadMib.toFixed(0)} MiB · TinyLID top-1 ${lr.lidTop1.correct}/${lr.lidTop1.total} (${(100 * lr.lidTop1.accuracy).toFixed(1)}%) · tinyasr_version ${lr.tinyasrVersion}, chunk ${lr.chunkMs} ms`);
    lines.push('');
    void lang;
  }
  fs.writeFileSync(mdPath, lines.join('\n') + '\n');
  console.log(`Markdown written to ${path.relative(process.cwd(), mdPath)}`);
}
