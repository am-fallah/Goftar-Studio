// Audio decoding orchestration: WAV fast path, native Web Audio decoding (decodeAudioData + OfflineAudioContext
// downmix/resample), and the FFmpeg WASM fallback for containers/codecs the browser cannot decode (with audio track
// selection and bounded 300 s windows for long files).

import { extractAudioFfmpeg, probeMedia, type AudioStreamInfo, type ProbeResult } from './ffmpeg';
import { resampleTo16k, TARGET_RATE } from './resample';
import { isWav, parseWav } from './wav';
import { FILE_CHUNK_SAMPLES } from '../engine/protocol';

export interface DecodedAudio {
  /** 16 kHz mono float32 PCM, in one or more chunks (native: one chunk; FFmpeg: one per ~300 s window) */
  chunks: Float32Array[];
  totalSamples: number;
  duration: number;
  usedFallback: boolean;
  container: string;
  /** Audio streams discovered by the FFmpeg probe (when the fallback ran) */
  streams?: AudioStreamInfo[];
  /** Chosen stream index (FFmpeg) */
  streamIndex?: number;
}

export type DecodeStage = 'reading' | 'native' | 'probing' | 'extracting' | 'done';

export interface DecodeOptions {
  /** Force the FFmpeg path (used when the user selected a specific audio track) */
  forceFallback?: boolean;
  /** Audio stream index for the FFmpeg path (from probeMedia) */
  streamIndex?: number;
  signal?: AbortSignal;
  onStage?: (stage: DecodeStage, detail?: string) => void;
  onProgress?: (fraction: number) => void;
  /** Total duration hint from a previous probe (avoids an extra probe exec) */
  probe?: ProbeResult;
}

const FALLBACK_EXT = new Set(['mkv', 'avi', 'ts', 'mts', 'm2ts', 'mpg', 'mpeg', 'vob', 'flv', 'wmv', 'wma', 'ogg', 'oga', 'opus', 'aiff', 'aif', 'caf', 'amr', '3gp', 'mxf', 'asf']);
const NATIVE_EXT = new Set(['wav', 'mp3', 'm4a', 'mp4', 'aac', 'webm', 'mov', 'm4v', 'flac', 'ogg', 'oga', 'opus', 'caf', 'aiff']);

export function extensionOf(name: string): string {
  const i = name.lastIndexOf('.');
  return i >= 0 ? name.slice(i + 1).toLowerCase() : '';
}

const abortErr = () => new DOMException('Transcription cancelled', 'AbortError');

function checkAbort(signal?: AbortSignal): void {
  if (signal?.aborted) throw abortErr();
}

async function decodeNative(buf: ArrayBuffer, name: string): Promise<{ pcm: Float32Array; container: string }> {
  if (isWav(buf)) {
    const wav = parseWav(buf);
    return { pcm: resampleTo16k(wav.data, wav.sampleRate), container: 'WAV' };
  }
  if (typeof OfflineAudioContext === 'undefined' || typeof AudioContext === 'undefined') {
    throw new Error('Web Audio decoding is not available in this browser');
  }
  const tmp = new AudioContext();
  let decoded: AudioBuffer;
  try {
    decoded = await tmp.decodeAudioData(buf.slice(0));
  } finally {
    void tmp.close();
  }
  const frames = Math.max(1, Math.ceil(decoded.duration * TARGET_RATE));
  const off = new OfflineAudioContext(1, frames, TARGET_RATE);
  const src = off.createBufferSource();
  src.buffer = decoded;
  src.connect(off.destination);
  src.start();
  const rendered = await off.startRendering();
  return { pcm: rendered.getChannelData(0).slice(), container: extensionOf(name).toUpperCase() || 'audio' };
}

/** Probe a media file with FFmpeg (loads the fallback core on first use). */
export async function probeMediaFile(file: Blob, name: string, signal?: AbortSignal): Promise<ProbeResult> {
  checkAbort(signal);
  const bytes = new Uint8Array(await file.arrayBuffer());
  checkAbort(signal);
  return probeMedia(bytes, name);
}

/**
 * Decode an audio/video file to 16 kHz mono float32. Tries the fast native path first (WAV parser, then Web Audio);
 * falls back to FFmpeg WASM when native decoding is unavailable or fails, or when `forceFallback` is set.
 */
export async function decodeMedia(file: Blob, name: string, opts: DecodeOptions = {}): Promise<DecodedAudio> {
  const { signal, onStage, onProgress } = opts;
  const ext = extensionOf(name);
  const mime = (file.type || '').toLowerCase();
  checkAbort(signal);
  onStage?.('reading');

  let nativeError: string | null = null;
  const mustFallback =
    opts.forceFallback ||
    FALLBACK_EXT.has(ext) ||
    (!NATIVE_EXT.has(ext) && !mime.startsWith('audio/') && !mime.startsWith('video/'));

  if (!mustFallback) {
    try {
      onStage?.('native');
      const buf = await file.arrayBuffer();
      checkAbort(signal);
      const { pcm, container } = await decodeNative(buf, name);
      checkAbort(signal);
      onStage?.('done');
      return {
        chunks: pcm.length ? [pcm] : [],
        totalSamples: pcm.length,
        duration: pcm.length / TARGET_RATE,
        usedFallback: false,
        container,
      };
    } catch (err) {
      if (err instanceof DOMException && err.name === 'AbortError') throw err;
      nativeError = err instanceof Error ? err.message : String(err);
    }
  }
  checkAbort(signal);

  // FFmpeg fallback
  const bytes = new Uint8Array(await file.arrayBuffer());
  checkAbort(signal);
  let probe = opts.probe;
  if (!probe) {
    onStage?.('probing');
    probe = await probeMedia(bytes, name);
    checkAbort(signal);
  }
  const stream =
    (opts.streamIndex !== undefined ? probe.audio.find((s) => s.index === opts.streamIndex) : undefined) ??
    probe.audio.find((s) => s.default) ??
    probe.audio[0];
  if (!stream) throw new Error(`No audio track found${nativeError ? ` (native decoder: ${nativeError})` : ''}`);

  onStage?.('extracting', stream.language ? `track ${stream.index} (${stream.language})` : `track ${stream.index}`);
  const chunks: Float32Array[] = [];
  let totalSamples = 0;
  await extractAudioFfmpeg(bytes, name, {
    streamIndex: stream.index,
    duration: probe.duration,
    signal,
    onProgress: (f) => onProgress?.(f),
    onSegment: (pcm) => {
      if (pcm.length) {
        chunks.push(pcm);
        totalSamples += pcm.length;
      }
    },
  });
  checkAbort(signal);
  onStage?.('done');
  if (!totalSamples) {
    throw new Error(nativeError ? `Could not decode the file (${nativeError}; FFmpeg returned no audio)` : 'The file contains no decodable audio');
  }
  return {
    chunks,
    totalSamples,
    duration: totalSamples / TARGET_RATE,
    usedFallback: true,
    container: probe.format || ext.toUpperCase() || 'media',
    streams: probe.audio,
    streamIndex: stream.index,
  };
}

/**
 * Yield exact-size chunks (5 s @ 16 kHz by default) from decoded PCM. When `release` is true, consumed source chunks
 * are replaced with empty arrays so memory can be reclaimed while a long file is being transcribed.
 */
export async function* chunkPcm(
  source: Float32Array[],
  chunkSize = FILE_CHUNK_SAMPLES,
  opts: { signal?: AbortSignal; release?: boolean } = {},
): AsyncGenerator<Float32Array> {
  let pending: Float32Array[] = [];
  let pendingLen = 0;
  const take = (n: number): Float32Array => {
    const out = new Float32Array(n);
    let off = 0;
    while (off < n) {
      const head = pending[0];
      const need = n - off;
      if (head.length <= need) {
        out.set(head, off);
        off += head.length;
        pending.shift();
      } else {
        out.set(head.subarray(0, need), off);
        pending[0] = head.subarray(need);
        off += need;
      }
    }
    pendingLen -= n;
    return out;
  };
  for (let i = 0; i < source.length; i++) {
    if (opts.signal?.aborted) throw abortErr();
    let cur = source[i];
    if (!cur.length) continue;
    if (opts.release) source[i] = new Float32Array(0);
    while (cur.length) {
      if (opts.signal?.aborted) throw abortErr();
      if (pendingLen >= chunkSize) {
        yield take(chunkSize);
        if (opts.signal?.aborted) throw abortErr();
      }
      // Move whole remaining block into the pending queue (no copy; subarray sharing is resolved by take()).
      pending.push(cur);
      pendingLen += cur.length;
      cur = new Float32Array(0);
    }
    while (pendingLen >= chunkSize) {
      yield take(chunkSize);
      if (opts.signal?.aborted) throw abortErr();
    }
  }
  if (pendingLen > 0) yield take(pendingLen);
  pending = [];
}

/** Concatenate PCM chunks into one array (used for short clips: LID, benchmarks, recording). */
export function concatPcm(chunks: Float32Array[], maxSamples = Infinity): Float32Array {
  let total = 0;
  for (const c of chunks) total += Math.min(c.length, Math.max(0, maxSamples - total));
  const out = new Float32Array(total);
  let off = 0;
  for (const c of chunks) {
    if (off >= total) break;
    const n = Math.min(c.length, total - off);
    out.set(c.subarray(0, n), off);
    off += n;
  }
  return out;
}
