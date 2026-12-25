// ASR worker: loads the real TinyASR WebAssembly runtime and moves bytes / JSON between it and the app.
// All recognition logic (streaming pass, re-decodes, Silero VAD, end-of-turn, paragraphing) lives inside the
// upstream library; this worker owns a small LRU of loaded models, one streaming session and one file job.

import helperSrc from './helper.js?raw';
import { instantiateEngine, type EngineInstance, type WasmExports } from './host';
import type { WorkerRequest, WorkerResponse, AsrWord, LiveEvent } from './protocol';

const scope = self as unknown as DedicatedWorkerGlobalScope;
const ERR_LEN = 512;
const API_VERSION = 10;

let host: EngineInstance | null = null;
let x: WasmExports | null = null;
let vadBytes: Uint8Array | null = null;
let paraBytes: Uint8Array | null = null;
let errBuf = 0;
let maxModels = 2;
let tick = 0;

interface LoadedModel {
  ptr: number;
  file: string;
  lastUsed: number;
}
const models = new Map<string, LoadedModel>();

interface FileJob {
  jobId: string;
  ptr: number;
  modelId: string;
  totalSamples: number;
  t0: number;
  totalPieces: number;
}
let activeFile: FileJob | null = null;

interface LiveSession {
  sessionId: string;
  ptr: number;
  modelId: string;
}
let activeLive: LiveSession | null = null;

const decoder = new TextDecoder();
const encoder = new TextEncoder();

function post(msg: WorkerResponse, transfer?: Transferable[]): void {
  if (transfer && transfer.length) scope.postMessage(msg, transfer);
  else scope.postMessage(msg);
}

function errText(err: unknown): string {
  if (err instanceof Error) return err.message || String(err);
  return String(err);
}

function mem(): Uint8Array {
  return new Uint8Array(host!.memory.buffer);
}

/** Read a NUL-terminated UTF-8 string from wasm memory (copies the bytes immediately). */
function readStr(p: number): string {
  if (!p) return '';
  const m = mem();
  let e = p;
  while (m[e]) e++;
  return decoder.decode(m.slice(p, e)); // slice() copies out of shared memory, which TextDecoder rejects
}

function allocBytes(bytes: Uint8Array): [number, number] {
  const p = x!.tinyasr_alloc(bytes.length);
  if (!p) throw new Error('TinyASR ran out of memory');
  mem().set(bytes, p);
  return [p, bytes.length];
}

function allocCstr(s: string): [number, number] {
  return allocBytes(encoder.encode(s + '\0'));
}

function freePair(pair: [number, number]): void {
  x!.tinyasr_dealloc(pair[0], pair[1]);
}

function withPcm<T>(a: Float32Array, fn: (ptr: number) => T): T {
  const bytes = a.length * 4;
  const p = x!.tinyasr_alloc(bytes);
  if (!p) throw new Error('TinyASR ran out of memory');
  new Float32Array(host!.memory.buffer, p, a.length).set(a);
  try {
    return fn(p);
  } finally {
    x!.tinyasr_dealloc(p, bytes);
  }
}

function parseEvents(p: number): LiveEvent[] {
  const s = readStr(p);
  if (!s) return [];
  try {
    const j = JSON.parse(s);
    return Array.isArray(j) ? (j as LiveEvent[]) : [];
  } catch (err) {
    post({ type: 'log', level: 'warn', message: `could not parse events JSON: ${errText(err)}` });
    return [];
  }
}

function loadModel(modelId: string, file: string, buf: ArrayBuffer): { ms: number; evicted: string[] } {
  const existing = models.get(modelId);
  if (existing) {
    existing.lastUsed = ++tick;
    return { ms: 0, evicted: [] };
  }
  const t = performance.now();
  const a = allocBytes(new Uint8Array(buf));
  const v = allocBytes(vadBytes!);
  const ptr = x!.tinyasr_load(a[0], a[1], v[0], v[1], errBuf, ERR_LEN);
  freePair(a);
  freePair(v);
  if (!ptr) throw new Error(readStr(errBuf) || `could not load ${file}`);
  if (paraBytes) {
    const pb = allocBytes(paraBytes);
    const ok = x!.tinyasr_set_para(ptr, pb[0], pb[1], errBuf, ERR_LEN);
    freePair(pb);
    if (!ok) post({ type: 'log', level: 'warn', message: `paragraph model rejected: ${readStr(errBuf)}` });
  }
  if (host!.helpers.length) x!.tinyasr_set_parallel_for(ptr, x!.tinyasr_web_parallel_for(), 0, host!.helpers.length + 1);
  models.set(modelId, { ptr, file, lastUsed: ++tick });

  // LRU eviction, never evicting the model a running job or session depends on.
  const evicted: string[] = [];
  while (models.size > maxModels) {
    const inUse = new Set<string>();
    if (activeFile) inUse.add(activeFile.modelId);
    if (activeLive) inUse.add(activeLive.modelId);
    const victims = [...models.entries()]
      .filter(([id]) => id !== modelId && !inUse.has(id))
      .sort((a, b) => a[1].lastUsed - b[1].lastUsed);
    if (!victims.length) break;
    const [victimId, victim] = victims[0];
    x!.tinyasr_free(victim.ptr);
    models.delete(victimId);
    evicted.push(victimId);
  }
  return { ms: performance.now() - t, evicted };
}

function modelPtr(modelId: string): LoadedModel {
  const m = models.get(modelId);
  if (!m) throw new Error(`model "${modelId}" is not loaded`);
  m.lastUsed = ++tick;
  return m;
}

function drainFile(job: FileJob): AsrWord[][] {
  const pieces: AsrWord[][] = [];
  for (let r; (r = x!.tinyasr_file_next(job.ptr)); ) {
    const s = readStr(r);
    if (!s) continue;
    try {
      const arr = JSON.parse(s);
      if (Array.isArray(arr)) pieces.push(arr as AsrWord[]);
    } catch (err) {
      post({ type: 'log', level: 'warn', message: `bad file piece JSON: ${errText(err)}` });
    }
  }
  return pieces;
}

function fileMeta(job: FileJob, pieces: AsrWord[][]): { pieces: AsrWord[][]; meta: { position: number; progress: number; lang: string; rtf: number } } {
  const position = x!.tinyasr_file_position(job.ptr);
  const dur = job.totalSamples / 16000;
  const progress = dur > 0 ? Math.min(1, Math.max(0, position / dur)) : 1;
  const elapsed = (performance.now() - job.t0) / 1000;
  const rtf = position > 0 ? elapsed / position : 0;
  return { pieces, meta: { position, progress, lang: readStr(x!.tinyasr_file_lang(job.ptr)), rtf } };
}

function freeFile(): void {
  if (!activeFile) return;
  x!.tinyasr_file_free(activeFile.ptr);
  activeFile = null;
}

function freeLive(): void {
  if (!activeLive) return;
  x!.tinyasr_session_free(activeLive.ptr);
  activeLive = null;
}

function startFile(m: Extract<WorkerRequest, { type: 'fileStart' }>): void {
  freeFile();
  const model = modelPtr(m.modelId);
  const lang = allocCstr(m.lang);
  mem()[errBuf] = 0;
  const ptr = x!.tinyasr_file_new(model.ptr, lang[0], m.beam || 1, errBuf, ERR_LEN);
  freePair(lang);
  if (!ptr) throw new Error(readStr(errBuf) || `could not start transcription (language "${m.lang}")`);
  if (m.hints && m.hints.trim()) {
    const t = allocCstr(m.hints.trim());
    x!.tinyasr_file_set_context(ptr, t[0], 0, 0, 0);
    freePair(t);
  }
  activeFile = { jobId: m.jobId, ptr, modelId: m.modelId, totalSamples: m.totalSamples, t0: performance.now(), totalPieces: 0 };
}

function startLive(m: Extract<WorkerRequest, { type: 'liveStart' }>): void {
  freeLive();
  const model = modelPtr(m.modelId);
  const lang = allocCstr(m.lang);
  const errTmp = x!.tinyasr_alloc(ERR_LEN);
  mem()[errTmp] = 0;
  const ptr = x!.tinyasr_session_new(model.ptr, lang[0], x!.tinyasr_clock(), m.beam || 1, m.lowCpu ? 1 : 0, errTmp, ERR_LEN);
  const err = readStr(errTmp);
  x!.tinyasr_dealloc(errTmp, ERR_LEN);
  freePair(lang);
  if (!ptr) throw new Error(err || `could not start live session (language "${m.lang}")`);
  if (m.hints && m.hints.trim()) {
    const t = allocCstr(m.hints.trim());
    x!.tinyasr_session_set_context(ptr, t[0], 0, 0, 0);
    freePair(t);
  }
  activeLive = { sessionId: m.sessionId, ptr, modelId: m.modelId };
  const events: LiveEvent[] = [];
  for (const chunk of m.replay ?? []) {
    const ev = withPcm(chunk, (p) => x!.tinyasr_session_push(ptr, p, chunk.length));
    events.push(...parseEvents(ev));
  }
  post({ type: 'liveEvents', sessionId: m.sessionId, events, reset: true, lang: m.lang });
}

scope.onmessage = async (ev: MessageEvent<WorkerRequest>) => {
  const m = ev.data;
  const context = {
    reqId: 'reqId' in m ? m.reqId : undefined,
    jobId: 'jobId' in m ? m.jobId : undefined,
    sessionId: 'sessionId' in m ? m.sessionId : undefined,
  };
  try {
    switch (m.type) {
      case 'init': {
        host = await instantiateEngine({
          wasm: m.wasm,
          wasmMT: m.wasmMT,
          threads: m.threads,
          helperSrc,
          crossOriginIsolated: scope.crossOriginIsolated === true,
        });
        x = host.ex;
        vadBytes = new Uint8Array(m.vad);
        paraBytes = m.para ? new Uint8Array(m.para) : null;
        maxModels = Math.max(1, m.maxModels || 2);
        errBuf = x.tinyasr_alloc(ERR_LEN);
        const version = x.tinyasr_version();
        post({ type: 'log', level: 'info', message: `TinyASR runtime v${version} ready (${host.threads} thread${host.threads > 1 ? 's' : ''}${host.multiThreaded ? ', shared memory' : ''})` });
        if (version !== API_VERSION) {
          post({ type: 'log', level: 'warn', message: `expected TinyASR API version ${API_VERSION}, got ${version}` });
        }
        post({ type: 'ready', threads: host.threads, multiThreaded: host.multiThreaded });
        break;
      }
      case 'setLimits': {
        maxModels = Math.max(1, m.maxModels || 2);
        break;
      }
      case 'loadModel': {
        const r = loadModel(m.modelId, m.file, m.buf);
        post({ type: 'modelLoaded', reqId: m.reqId, modelId: m.modelId, ms: r.ms, evicted: r.evicted });
        if (r.evicted.length) post({ type: 'log', level: 'info', message: `unloaded least-recently-used model(s): ${r.evicted.join(', ')}` });
        break;
      }
      case 'unloadModel': {
        const existing = models.get(m.modelId);
        if (existing && activeFile?.modelId !== m.modelId && activeLive?.modelId !== m.modelId) {
          x!.tinyasr_free(existing.ptr);
          models.delete(m.modelId);
        }
        post({ type: 'modelUnloaded', reqId: m.reqId, modelId: m.modelId });
        break;
      }
      case 'fileStart': {
        startFile(m);
        break;
      }
      case 'filePush': {
        const job = activeFile;
        if (!job || job.jobId !== m.jobId) throw new Error('file job is not active');
        const pcm = m.pcm;
        withPcm(pcm, (p) => x!.tinyasr_file_push(job.ptr, p, pcm.length));
        const drained = drainFile(job);
        job.totalPieces += drained.length;
        const { pieces, meta } = fileMeta(job, drained);
        post({ type: 'filePieces', jobId: job.jobId, pieces, meta });
        break;
      }
      case 'fileFinish': {
        const job = activeFile;
        if (!job || job.jobId !== m.jobId) {
          post({ type: 'fileDone', jobId: m.jobId, pieces: [], lang: '', rtf: 0, inferenceMs: 0, totalPieces: 0 });
          break;
        }
        x!.tinyasr_file_finish(job.ptr);
        const pieces: AsrWord[][] = [];
        for (let r; (r = x!.tinyasr_file_next(job.ptr)); ) {
          const s = readStr(r);
          if (s) {
            try {
              const arr = JSON.parse(s);
              if (Array.isArray(arr)) pieces.push(arr as AsrWord[]);
            } catch {
              /* ignore malformed piece */
            }
          }
        }
        const lang = readStr(x!.tinyasr_file_lang(job.ptr));
        const inferenceMs = performance.now() - job.t0;
        const dur = job.totalSamples / 16000;
        const rtf = dur > 0 ? inferenceMs / 1000 / dur : 0;
        job.totalPieces += pieces.length;
        const totalPieces = job.totalPieces;
        x!.tinyasr_file_free(job.ptr);
        activeFile = null;
        post({ type: 'fileDone', jobId: job.jobId, pieces, lang, rtf, inferenceMs, totalPieces });
        break;
      }
      case 'fileCancel': {
        if (activeFile && activeFile.jobId === m.jobId) freeFile();
        post({ type: 'fileCancelled', jobId: m.jobId });
        break;
      }
      case 'liveStart': {
        startLive(m);
        break;
      }
      case 'livePush': {
        const live = activeLive;
        if (!live || live.sessionId !== m.sessionId) break;
        const pcm = m.pcm;
        const evPtr = withPcm(pcm, (p) => x!.tinyasr_session_push(live.ptr, p, pcm.length));
        const events = parseEvents(evPtr);
        if (events.length) post({ type: 'liveEvents', sessionId: live.sessionId, events });
        break;
      }
      case 'liveFinish': {
        const live = activeLive;
        if (!live || live.sessionId !== m.sessionId) {
          post({ type: 'liveEvents', sessionId: m.sessionId, events: [], final: true });
          break;
        }
        const events = parseEvents(x!.tinyasr_session_finish(live.ptr));
        x!.tinyasr_session_free(live.ptr);
        activeLive = null;
        post({ type: 'liveEvents', sessionId: live.sessionId, events, final: true });
        break;
      }
      case 'liveCancel': {
        if (activeLive && activeLive.sessionId === m.sessionId) freeLive();
        post({ type: 'liveCancelled', sessionId: m.sessionId });
        break;
      }
    }
  } catch (err) {
    post({ type: 'error', ...context, message: errText(err) });
  }
};
