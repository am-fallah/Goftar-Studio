// FFmpeg WASM fallback: probes containers and extracts 16 kHz mono float32 audio when the browser cannot decode a
// file natively (MKV, AVI, MPEG-TS, some MOV/codec combinations, multi-track files). Files are processed in bounded
// time windows (~300 s) so memory stays bounded for long recordings.

import { FFmpeg } from '@ffmpeg/ffmpeg';

export interface AudioStreamInfo {
  /** Absolute stream index as used with `-map 0:<index>` */
  index: number;
  codec: string;
  channels: number;
  sampleRate: number;
  language: string | null;
  title: string | null;
  default: boolean;
}

export interface ProbeResult {
  duration: number;
  format: string;
  audio: AudioStreamInfo[];
  videoStreams: number;
}

/** Parse the human-readable log FFmpeg prints for `-i <file>` (there is no ffprobe in the single-file core). */
export function parseFfmpegProbeLog(lines: string[]): ProbeResult {
  let duration = 0;
  let format = '';
  const audio: AudioStreamInfo[] = [];
  let videoStreams = 0;
  for (const raw of lines) {
    const line = raw.trim();
    const fm = /Input #0, ([^,]+), from /.exec(line);
    if (fm) {
      format = fm[1];
      continue;
    }
    const dm = /Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)/.exec(line);
    if (dm) {
      duration = Number(dm[1]) * 3600 + Number(dm[2]) * 60 + Number(dm[3]);
      continue;
    }
    const sm = /Stream #0:(\d+)(?:\[[^\]]*\])?(?:\(([^)]*)\))?:\s*(Audio|Video):\s*([A-Za-z0-9_]+)(.*)$/.exec(line);
    if (!sm) continue;
    const index = Number(sm[1]);
    const language = sm[2] ? sm[2] : null;
    const kind = sm[3];
    const codec = sm[4];
    const rest = sm[5] || '';
    if (kind === 'Video') {
      videoStreams++;
      continue;
    }
    const sr = /(\d+) Hz/.exec(rest);
    let channels = 1;
    if (/mono/.test(rest)) channels = 1;
    else if (/stereo/.test(rest)) channels = 2;
    else {
      const cm = /(\d+) channels/.exec(rest);
      if (cm) channels = Number(cm[1]);
    }
    const title = /title\s*:\s*(.+)$/i.exec(line)?.[1]?.trim() ?? null;
    audio.push({
      index,
      codec,
      channels,
      sampleRate: sr ? Number(sr[1]) : 0,
      language,
      title,
      default: /\(default\)/.test(line),
    });
  }
  return { duration, format, audio, videoStreams };
}

let ffmpegPromise: Promise<FFmpeg> | null = null;
let logSink: ((line: string) => void) | null = null;

async function loadFfmpeg(): Promise<FFmpeg> {
  if (ffmpegPromise) return ffmpegPromise;
  ffmpegPromise = (async () => {
    const ff = new FFmpeg();
    ff.on('log', ({ message }) => {
      logSink?.(message);
    });
    const abs = (p: string) => new URL(p, window.location.origin).href;
    await ff.load({
      coreURL: abs('/ffmpeg/esm/ffmpeg-core.js'),
      wasmURL: abs('/ffmpeg/esm/ffmpeg-core.wasm'),
      classWorkerURL: abs('/ffmpeg/ffmpeg/worker.js'),
    });
    return ff;
  })().catch((err) => {
    ffmpegPromise = null;
    throw new Error(`Could not start the FFmpeg fallback: ${err instanceof Error ? err.message : String(err)}`);
  });
  return ffmpegPromise;
}

/** True once the FFmpeg core has been loaded (it is cached by the service worker after first use). */
export function ffmpegLoaded(): boolean {
  return ffmpegPromise !== null;
}

async function writeInput(ff: FFmpeg, data: Uint8Array, name: string): Promise<string> {
  const safe = 'input_' + name.replace(/[^A-Za-z0-9._-]/g, '_');
  // ffmpeg.writeFile() transfers the given buffer to its worker (detaching it), so hand it a private copy: callers
  // keep their bytes (the same probe/extract sequence writes the file twice) and views into larger buffers are safe.
  await ff.writeFile(safe, new Uint8Array(data));
  return safe;
}

// One FFmpeg instance is shared across the app (loading the 31 MB core once); its log sink and virtual files are
// global, so operations are serialized here: a track inspection waits for a running extraction instead of interleaving.
let ffmpegQueue: Promise<void> = Promise.resolve();
function withFfmpegLock<T>(fn: () => Promise<T>): Promise<T> {
  const run = ffmpegQueue.then(fn, fn);
  ffmpegQueue = run.then(
    () => undefined,
    () => undefined,
  );
  return run;
}

function cleanFfmpegError(lines: string[]): string {
  const tail = lines.filter((l) => /error|invalid|failed|no such|unknown|not found/i.test(l)).slice(-4);
  return tail.join(' | ') || 'FFmpeg exited with an error';
}

/** Probe a media file (duration, audio tracks, container) with FFmpeg. */
export function probeMedia(data: Uint8Array, name: string): Promise<ProbeResult> {
  const copy = new Uint8Array(data);
  return withFfmpegLock(() => probeMediaLocked(copy, name));
}

async function probeMediaLocked(data: Uint8Array, name: string): Promise<ProbeResult> {
  const ff = await loadFfmpeg();
  const input = await writeInput(ff, data, name);
  const lines: string[] = [];
  logSink = (line) => lines.push(line);
  try {
    await ff.exec(['-hide_banner', '-i', input]);
  } catch {
    // `-i` without an output exits with status 1 after printing the stream table; that is expected.
  } finally {
    logSink = null;
  }
  try {
    await ff.deleteFile(input);
  } catch {
    /* ignore */
  }
  const probe = parseFfmpegProbeLog(lines);
  if (!probe.audio.length) throw new Error(`No audio track found (${probe.format || 'unknown format'}). ${cleanFfmpegError(lines)}`);
  return probe;
}

/**
 * Extract 16 kHz mono float32 PCM for one audio stream. Runs FFmpeg once per `windowSec`-second window so long files
 * do not need a single giant output buffer. Returns the total number of samples extracted.
 */
export function extractAudioFfmpeg(
  data: Uint8Array,
  name: string,
  opts: {
    streamIndex: number;
    duration: number;
    windowSec?: number;
    signal?: AbortSignal;
    onSegment: (pcm: Float32Array, startSec: number, durationSec: number) => Promise<void> | void;
    onProgress?: (fraction: number) => void;
  },
): Promise<{ totalSamples: number; sampleRate: 16000 }> {
  // Copy eagerly: the caller's buffer may be freed while this operation waits for its turn.
  const copy = new Uint8Array(data);
  return withFfmpegLock(() => extractAudioFfmpegLocked(copy, name, opts));
}

async function extractAudioFfmpegLocked(
  data: Uint8Array,
  name: string,
  opts: {
    streamIndex: number;
    duration: number;
    windowSec?: number;
    signal?: AbortSignal;
    onSegment: (pcm: Float32Array, startSec: number, durationSec: number) => Promise<void> | void;
    onProgress?: (fraction: number) => void;
  },
): Promise<{ totalSamples: number; sampleRate: 16000 }> {
  const ff = await loadFfmpeg();
  const input = await writeInput(ff, data, name);
  const win = Math.max(30, opts.windowSec ?? 300);
  const total = opts.duration > 0 ? opts.duration : 0;
  let start = 0;
  let totalSamples = 0;
  let done = false;
  const out = 'segment.pcm';
  const lines: string[] = [];
  try {
    // When the duration is unknown, keep asking for windows until a short segment comes back.
    while (!done) {
      if (opts.signal?.aborted) throw new DOMException('Transcription cancelled', 'AbortError');
      const args = ['-hide_banner', '-nostdin', '-y'];
      args.push('-ss', String(start));
      if (total > 0) args.push('-t', String(win));
      args.push('-i', input, '-map', `0:${opts.streamIndex}`, '-vn', '-ac', '1', '-ar', '16000', '-f', 'f32le', '-acodec', 'pcm_f32le', out);
      lines.length = 0;
      logSink = (line) => lines.push(line);
      let rc = 0;
      try {
        rc = await ff.exec(args);
      } finally {
        logSink = null;
      }
      if (rc !== 0) {
        if (totalSamples === 0) throw new Error(`FFmpeg could not decode the audio track. ${cleanFfmpegError(lines)}`);
        break;
      }
      let bytes: Uint8Array;
      try {
        const res = await ff.readFile(out);
        bytes = res instanceof Uint8Array ? res : new TextEncoder().encode(String(res));
      } catch {
        break;
      }
      try {
        await ff.deleteFile(out);
      } catch {
        /* ignore */
      }
      // Copy into an aligned buffer (readFile memory may be recycled by the next exec).
      const samples = Math.floor(bytes.byteLength / 4);
      if (samples === 0) break;
      const aligned = new Uint8Array(samples * 4);
      aligned.set(bytes.subarray(0, samples * 4));
      const pcm = new Float32Array(aligned.buffer);
      const segDur = pcm.length / 16000;
      await opts.onSegment(pcm, start, segDur);
      totalSamples += pcm.length;
      start += segDur;
      opts.onProgress?.(total > 0 ? Math.min(1, start / total) : 1);
      if (total > 0 && start >= total - 0.05) done = true;
      // Unknown duration: a segment shorter than the window means we reached the end.
      if (total <= 0 && segDur < win - 0.5) done = true;
    }
  } finally {
    try {
      await ff.deleteFile(input);
    } catch {
      /* ignore */
    }
  }
  return { totalSamples, sampleRate: 16000 };
}
