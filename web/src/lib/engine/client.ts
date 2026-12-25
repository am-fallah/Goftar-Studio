// Main-thread clients for the ASR and tinylid workers. Owns asset fetching, request/response correlation,
// chunked (back-pressured) file transcription and live session messaging.

import { CORE_ASSETS, RUNTIME_FILES, UPSTREAM } from '../models/catalog';
import type { Settings } from '../types';
import { sha256Hex, uid } from '../util';
import {
  type AsrWord,
  type FilePieceMeta,
  type LidRequest,
  type LidResponse,
  type LiveEvent,
  type WorkerRequest,
  type WorkerResponse,
} from './protocol';

export async function gunzipBuf(buf: ArrayBuffer): Promise<ArrayBuffer> {
  const bytes = new Uint8Array(buf);
  if (bytes.length < 2 || bytes[0] !== 0x1f || bytes[1] !== 0x8b) {
    // Not gzip: assume it is already raw (plain-file mirror).
    return buf;
  }
  const stream = new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'));
  return new Response(stream).arrayBuffer();
}

async function fetchVerified(url: string, opts: { sha256?: string; gz?: boolean; label: string }): Promise<ArrayBuffer> {
  const res = await fetch(url, { cache: 'force-cache' });
  if (!res.ok) throw new Error(`${opts.label}: HTTP ${res.status} (${url})`);
  let buf = await res.arrayBuffer();
  if (opts.gz) buf = await gunzipBuf(buf);
  if (opts.sha256) {
    const actual = await sha256Hex(buf);
    if (actual !== opts.sha256) {
      throw new Error(`${opts.label}: integrity check failed — SHA-256 ${actual.slice(0, 12)}… does not match the pinned ${opts.sha256.slice(0, 12)}…`);
    }
  }
  return buf;
}

export interface RuntimeAssets {
  wasm: ArrayBuffer;
  wasmMT: ArrayBuffer | null;
  vad: ArrayBuffer;
  para: ArrayBuffer | null;
  tinylid: ArrayBuffer | null;
  relaxed: boolean;
  requestedThreads: number;
}

/** Fetch the pinned WebAssembly builds and core runtime assets, verifying every byte against the catalog. */
export async function loadRuntimeAssets(settings: Pick<Settings, 'useRelaxedSimd' | 'useThreads'>, includeLid: boolean): Promise<RuntimeAssets> {
  const isolated = typeof globalThis.crossOriginIsolated !== 'undefined' && globalThis.crossOriginIsolated === true;
  const canThread = settings.useThreads && isolated && typeof SharedArrayBuffer === 'function';
  const requestedThreads = canThread ? Math.min(4, Math.max(1, navigator.hardwareConcurrency || 1)) : 1;

  const plain = RUNTIME_FILES['tinyasr.wasm'];
  const relaxed = RUNTIME_FILES['tinyasr-relaxed.wasm'];
  const mtPlain = RUNTIME_FILES['tinyasr-mt.wasm'];
  const mtRelaxed = RUNTIME_FILES['tinyasr-mt-relaxed.wasm'];

  const plainBuf = await fetchVerified(plain.url, { sha256: plain.sha256, label: 'tinyasr.wasm' });
  let useRelaxed = false;
  let single = plainBuf;
  if (settings.useRelaxedSimd) {
    try {
      const relBuf = await fetchVerified(relaxed.url, { sha256: relaxed.sha256, label: 'tinyasr-relaxed.wasm' });
      if (WebAssembly.validate(relBuf)) {
        useRelaxed = true;
        single = relBuf;
      }
    } catch {
      // Relayed SIMD build unavailable or invalid: plain build still works.
    }
  }

  let wasmMT: ArrayBuffer | null = null;
  if (requestedThreads > 1) {
    const info = useRelaxed ? mtRelaxed : mtPlain;
    try {
      const mt = await fetchVerified(info.url, { sha256: info.sha256, label: info.url });
      if (WebAssembly.validate(mt)) wasmMT = mt;
    } catch {
      wasmMT = null;
    }
  }

  const vad = await fetchVerified(CORE_ASSETS['silero_vad.onnx'].url, {
    sha256: CORE_ASSETS['silero_vad.onnx'].sha256,
    gz: true,
    label: 'silero_vad.onnx',
  });
  let para: ArrayBuffer | null = null;
  try {
    para = await fetchVerified(CORE_ASSETS['tinypar.tpar'].url, {
      sha256: CORE_ASSETS['tinypar.tpar'].sha256,
      gz: true,
      label: 'tinypar.tpar',
    });
  } catch {
    para = null; // paragraph formatting is optional
  }
  let tinylid: ArrayBuffer | null = null;
  if (includeLid) {
    tinylid = await fetchVerified(CORE_ASSETS['tinylid.bin'].url, {
      sha256: CORE_ASSETS['tinylid.bin'].sha256,
      gz: true,
      label: 'tinylid.bin',
    });
  }
  return { wasm: single, wasmMT, vad, para, tinylid, relaxed: useRelaxed, requestedThreads };
}

export interface EngineInfo {
  threads: number;
  multiThreaded: boolean;
  relaxed: boolean;
  apiVersion: number;
}

export type EngineState = 'idle' | 'loading' | 'ready' | 'error';

export interface FileJobOptions {
  jobId?: string;
  modelId: string;
  lang: string;
  beam: number;
  hints?: string;
  totalSamples: number;
  signal?: AbortSignal;
}

export interface FileCallbacks {
  onPieces?: (pieces: AsrWord[][], meta: FilePieceMeta) => void;
  onProgress?: (meta: FilePieceMeta) => void;
}

export interface FileResult {
  jobId: string;
  lang: string;
  rtf: number;
  inferenceMs: number;
  pieces: AsrWord[][];
}

export interface LiveStartOptions {
  sessionId: string;
  modelId: string;
  lang: string;
  beam: number;
  lowCpu: boolean;
  hints?: string;
  replay?: Float32Array[];
}

const abortError = (): DOMException => new DOMException('Transcription cancelled', 'AbortError');

export class EngineClient {
  state: EngineState = 'idle';
  info: EngineInfo | null = null;
  error: string | null = null;
  /** Models currently held in the worker (LRU) */
  loaded = new Set<string>();

  private worker: Worker | null = null;
  private initPromise: Promise<EngineInfo> | null = null;
  private seq = 0;
  private pending = new Map<number, { resolve: (v: WorkerResponse) => void; reject: (e: Error) => void }>();
  private logListeners = new Set<(level: string, message: string) => void>();
  private stateListeners = new Set<() => void>();

  private fileHooks: { jobId: string; onPieces: (pieces: AsrWord[][], meta: FilePieceMeta) => void; onProgress: (meta: FilePieceMeta) => void } | null = null;
  private fileAck: { jobId: string; resolve: () => void; reject: (e: Error) => void } | null = null;
  private fileDone: { jobId: string; resolve: (r: FileResult) => void; reject: (e: Error) => void } | null = null;

  private liveHooks: { sessionId: string; onEvents: (events: LiveEvent[]) => void; onFinal: (events: LiveEvent[]) => void } | null = null;
  private liveStartWaiter: { sessionId: string; resolve: (events: LiveEvent[]) => void; reject: (e: Error) => void } | null = null;
  private liveFinalWaiter: { sessionId: string; resolve: () => void } | null = null;

  constructor(private readonly settings: Pick<Settings, 'useThreads' | 'useRelaxedSimd' | 'maxLoadedModels'>) {}

  onLog(cb: (level: string, message: string) => void): () => void {
    this.logListeners.add(cb);
    return () => this.logListeners.delete(cb);
  }

  onState(cb: () => void): () => void {
    this.stateListeners.add(cb);
    return () => this.stateListeners.delete(cb);
  }

  private setState(s: EngineState, err: string | null = null): void {
    this.state = s;
    this.error = err;
    for (const cb of this.stateListeners) cb();
  }

  private log(level: string, message: string): void {
    for (const cb of this.logListeners) cb(level, message);
  }

  /** Initialize (or return the existing) ASR worker. Loads and verifies WASM + core assets. */
  init(threadsOverride?: number): Promise<EngineInfo> {
    if (this.initPromise) return this.initPromise;
    this.setState('loading');
    this.initPromise = (async () => {
      const assets = await loadRuntimeAssets(this.settings, false);
      if (threadsOverride && threadsOverride >= 1) assets.requestedThreads = threadsOverride;
      const worker = new Worker(new URL('./asr.worker.ts', import.meta.url), { type: 'module', name: 'goftar-asr' });
      this.worker = worker;
      const ready = new Promise<EngineInfo>((resolve, reject) => {
        this.pending.set(-1, { resolve: (m) => resolve(m as unknown as EngineInfo), reject });
      });
      worker.onmessage = (ev: MessageEvent<WorkerResponse>) => this.handleMessage(ev.data);
      worker.onerror = (ev) => {
        const message = ev.message || 'ASR worker crashed';
        this.log('error', message);
        this.failAll(new Error(message));
        this.setState('error', message);
      };
      worker.onmessageerror = () => this.log('error', 'ASR worker message could not be deserialized');
      const msg: WorkerRequest = {
        type: 'init',
        wasm: assets.wasm,
        wasmMT: assets.wasmMT,
        vad: assets.vad,
        para: assets.para,
        threads: assets.requestedThreads,
        helperSrc: '',
        maxModels: this.settings.maxLoadedModels,
      };
      // helperSrc is injected from the worker's own bundled copy; the field is required by the protocol type.
      const transfer: Transferable[] = [assets.wasm, assets.vad];
      if (assets.wasmMT) transfer.push(assets.wasmMT);
      if (assets.para) transfer.push(assets.para);
      worker.postMessage(msg, transfer);
      const info = await ready;
      this.info = { ...info, relaxed: assets.relaxed, apiVersion: UPSTREAM.apiVersion };
      this.setState('ready');
      return this.info;
    })().catch((err) => {
      const message = err instanceof Error ? err.message : String(err);
      this.initPromise = null;
      this.setState('error', message);
      throw err;
    });
    return this.initPromise;
  }

  private failAll(err: Error): void {
    const p = this.pending;
    this.pending = new Map();
    for (const [, w] of p) w.reject(err);
    if (this.fileAck) {
      this.fileAck.reject(err);
      this.fileAck = null;
    }
    if (this.fileDone) {
      this.fileDone.reject(err);
      this.fileDone = null;
    }
    if (this.liveStartWaiter) {
      this.liveStartWaiter.reject(err);
      this.liveStartWaiter = null;
    }
    if (this.liveFinalWaiter) {
      this.liveFinalWaiter.resolve();
      this.liveFinalWaiter = null;
    }
  }

  private request<T extends WorkerResponse>(msg: WorkerRequest, transfer?: Transferable[]): Promise<T> {
    const worker = this.worker;
    if (!worker) return Promise.reject(new Error('ASR worker is not initialized'));
    const reqId = ++this.seq;
    (msg as { reqId?: number }).reqId = reqId;
    return new Promise<T>((resolve, reject) => {
      this.pending.set(reqId, { resolve: resolve as (v: WorkerResponse) => void, reject });
      if (transfer && transfer.length) worker.postMessage(msg, transfer);
      else worker.postMessage(msg);
    });
  }

  async loadModel(modelId: string, buf: ArrayBuffer): Promise<{ ms: number; evicted: string[] }> {
    const res = await this.request<Extract<WorkerResponse, { type: 'modelLoaded' }>>(
      { type: 'loadModel', reqId: 0, modelId, file: `${modelId}.tzf`, buf },
      [buf],
    );
    this.loaded.add(modelId);
    for (const e of res.evicted) this.loaded.delete(e);
    return { ms: res.ms, evicted: res.evicted };
  }

  async unloadModel(modelId: string): Promise<void> {
    if (!this.worker) return;
    await this.request({ type: 'unloadModel', reqId: 0, modelId });
    this.loaded.delete(modelId);
  }

  setLimits(maxModels: number): void {
    if (this.worker) this.worker.postMessage({ type: 'setLimits', maxModels } satisfies WorkerRequest);
  }

  handleMessage(m: WorkerResponse): void {
    switch (m.type) {
      case 'ready': {
        const w = this.pending.get(-1);
        this.pending.delete(-1);
        w?.resolve({ type: 'ready', threads: m.threads, multiThreaded: m.multiThreaded });
        break;
      }
      case 'modelLoaded':
      case 'modelUnloaded': {
        const w = this.pending.get(m.reqId);
        this.pending.delete(m.reqId);
        w?.resolve(m);
        break;
      }
      case 'filePieces': {
        if (this.fileHooks?.jobId === m.jobId) {
          if (m.pieces.length) this.fileHooks.onPieces(m.pieces, m.meta);
          this.fileHooks.onProgress(m.meta);
        }
        if (this.fileAck?.jobId === m.jobId) {
          const a = this.fileAck;
          this.fileAck = null;
          a.resolve();
        }
        break;
      }
      case 'fileDone': {
        if (this.fileHooks?.jobId === m.jobId && m.pieces.length) {
          this.fileHooks.onPieces(m.pieces, {
            position: m.inferenceMs > 0 ? m.inferenceMs / 1000 / Math.max(m.rtf, 1e-6) : 0,
            progress: 1,
            lang: m.lang,
            rtf: m.rtf,
          });
        }
        if (this.fileDone?.jobId === m.jobId) {
          const d = this.fileDone;
          this.fileDone = null;
          d.resolve({ jobId: m.jobId, lang: m.lang, rtf: m.rtf, inferenceMs: m.inferenceMs, pieces: m.pieces });
        }
        break;
      }
      case 'fileCancelled': {
        if (this.fileAck?.jobId === m.jobId) {
          const a = this.fileAck;
          this.fileAck = null;
          a.reject(abortError());
        }
        break;
      }
      case 'liveEvents': {
        if (m.reset) {
          if (this.liveStartWaiter?.sessionId === m.sessionId) {
            const w = this.liveStartWaiter;
            this.liveStartWaiter = null;
            w.resolve(m.events);
          }
          break;
        }
        if (m.final) {
          if (this.liveHooks?.sessionId === m.sessionId) this.liveHooks.onFinal(m.events);
          if (this.liveFinalWaiter?.sessionId === m.sessionId) {
            this.liveFinalWaiter.resolve();
            this.liveFinalWaiter = null;
          }
          break;
        }
        if (this.liveHooks?.sessionId === m.sessionId) this.liveHooks.onEvents(m.events);
        break;
      }
      case 'liveCancelled': {
        if (this.liveStartWaiter?.sessionId === m.sessionId) {
          const w = this.liveStartWaiter;
          this.liveStartWaiter = null;
          w.reject(abortError());
        }
        if (this.liveFinalWaiter?.sessionId === m.sessionId) {
          this.liveFinalWaiter.resolve();
          this.liveFinalWaiter = null;
        }
        break;
      }
      case 'error': {
        const err = new Error(m.message);
        if (m.reqId !== undefined) {
          const w = this.pending.get(m.reqId);
          this.pending.delete(m.reqId);
          w?.reject(err);
          break;
        }
        this.log('error', m.message);
        // An init failure arrives without a request id: fail the pending `ready` waiter instead of hanging forever.
        if (!m.jobId && !m.sessionId) {
          const w = this.pending.get(-1);
          if (w) {
            this.pending.delete(-1);
            this.initPromise = null;
            this.setState('error', m.message);
            w.reject(err);
          }
        }
        if (m.jobId) {
          if (this.fileAck?.jobId === m.jobId) {
            const a = this.fileAck;
            this.fileAck = null;
            a.reject(err);
          }
          if (this.fileDone?.jobId === m.jobId) {
            const d = this.fileDone;
            this.fileDone = null;
            d.reject(err);
          }
        }
        if (m.sessionId) {
          if (this.liveStartWaiter?.sessionId === m.sessionId) {
            const w = this.liveStartWaiter;
            this.liveStartWaiter = null;
            w.reject(err);
          }
          if (this.liveFinalWaiter?.sessionId === m.sessionId) {
            this.liveFinalWaiter.resolve();
            this.liveFinalWaiter = null;
          }
        }
        break;
      }
      case 'log':
        this.log(m.level, m.message);
        break;
    }
  }

  /**
   * Transcribe 16 kHz mono PCM with the file API. Chunks are pushed one at a time with back-pressure (the next chunk
   * is only sent after the worker reports progress for the previous one), so memory stays bounded and cancellation
   * takes effect within one chunk.
   */
  async transcribeFile(opts: FileJobOptions, chunks: AsyncIterable<Float32Array> | Iterable<Float32Array>, cbs: FileCallbacks = {}): Promise<FileResult> {
    const worker = this.worker;
    if (!worker) throw new Error('ASR worker is not initialized');
    if (opts.signal?.aborted) throw abortError();
    const jobId = opts.jobId ?? uid('job');
    const pieces: AsrWord[][] = [];
    const hooks = {
      jobId,
      onPieces: (p: AsrWord[][], meta: FilePieceMeta) => {
        pieces.push(...p);
        cbs.onPieces?.(p, meta);
      },
      onProgress: (meta: FilePieceMeta) => cbs.onProgress?.(meta),
    };
    this.fileHooks = hooks;

    let aborted = false;
    const onAbort = () => {
      aborted = true;
      worker.postMessage({ type: 'fileCancel', jobId } satisfies WorkerRequest);
      if (this.fileAck?.jobId === jobId) {
        const a = this.fileAck;
        this.fileAck = null;
        a.reject(abortError());
      }
      if (this.fileDone?.jobId === jobId) {
        const d = this.fileDone;
        this.fileDone = null;
        d.reject(abortError());
      }
    };
    opts.signal?.addEventListener('abort', onAbort, { once: true });

    try {
      worker.postMessage({
        type: 'fileStart',
        jobId,
        modelId: opts.modelId,
        lang: opts.lang,
        beam: opts.beam,
        hints: opts.hints,
        totalSamples: opts.totalSamples,
      } satisfies WorkerRequest);

      for await (const raw of chunks) {
        if (aborted || opts.signal?.aborted) throw abortError();
        // Transfer an owned, exactly-sized buffer.
        const pcm = raw.byteOffset === 0 && raw.buffer.byteLength === raw.byteLength ? raw : raw.slice();
        if (!pcm.length) continue;
        const ack = new Promise<void>((resolve, reject) => {
          this.fileAck = { jobId, resolve, reject };
        });
        worker.postMessage({ type: 'filePush', jobId, pcm } satisfies WorkerRequest, [pcm.buffer]);
        await ack;
      }
      if (aborted || opts.signal?.aborted) throw abortError();

      const done = await new Promise<Extract<WorkerResponse, { type: 'fileDone' }>>((resolve, reject) => {
        this.fileDone = {
          jobId,
          resolve: (r) => resolve({ type: 'fileDone', jobId: r.jobId, pieces: [], lang: r.lang, rtf: r.rtf, inferenceMs: r.inferenceMs, totalPieces: pieces.length }),
          reject,
        };
        worker.postMessage({ type: 'fileFinish', jobId } satisfies WorkerRequest);
      });
      return { jobId, lang: done.lang, rtf: done.rtf, inferenceMs: done.inferenceMs, pieces };
    } catch (err) {
      // Make sure the worker forgets the job even if the failure came from the worker side.
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        worker.postMessage({ type: 'fileCancel', jobId } satisfies WorkerRequest);
      }
      throw err;
    } finally {
      opts.signal?.removeEventListener('abort', onAbort);
      if (this.fileAck?.jobId === jobId) this.fileAck = null;
      if (this.fileDone?.jobId === jobId) this.fileDone = null;
      if (this.fileHooks === hooks) this.fileHooks = null;
    }
  }

  /** Start (or restart) the live streaming session. Resolves with the events produced while replaying `replay`. */
  liveStart(opts: LiveStartOptions): Promise<LiveEvent[]> {
    const worker = this.worker;
    if (!worker) return Promise.reject(new Error('ASR worker is not initialized'));
    // A new liveStart implicitly frees the previous session in the worker. Hooks already bound for this session
    // (EngineClient.bindLiveSession) are kept; otherwise events are routed to no-ops until the caller binds them.
    if (this.liveHooks?.sessionId !== opts.sessionId) {
      this.liveHooks = { sessionId: opts.sessionId, onEvents: () => {}, onFinal: () => {} };
    }
    return new Promise<LiveEvent[]>((resolve, reject) => {
      this.liveStartWaiter = { sessionId: opts.sessionId, resolve, reject };
      // Always copy: replay chunks are owned by the caller (the live recording buffer) and must survive the transfer.
      const replay = (opts.replay ?? []).map((c) => c.slice());
      const transfer = replay.map((c) => c.buffer);
      worker.postMessage(
        {
          type: 'liveStart',
          sessionId: opts.sessionId,
          modelId: opts.modelId,
          lang: opts.lang,
          beam: opts.beam,
          lowCpu: opts.lowCpu,
          hints: opts.hints,
          replay,
        } satisfies WorkerRequest,
        transfer,
      );
    });
  }

  setLiveHooks(hooks: { onEvents: (events: LiveEvent[]) => void; onFinal: (events: LiveEvent[]) => void } | null): void {
    if (!hooks) {
      this.liveHooks = null;
      return;
    }
    this.liveHooks = { sessionId: this.liveHooks?.sessionId ?? '', ...hooks };
  }

  livePush(sessionId: string, pcm: Float32Array): void {
    const worker = this.worker;
    if (!worker) return;
    const buf = pcm.byteOffset === 0 && pcm.buffer.byteLength === pcm.byteLength ? pcm : pcm.slice();
    worker.postMessage({ type: 'livePush', sessionId, pcm: buf } satisfies WorkerRequest, [buf.buffer]);
  }

  /** Finish the live session; resolves once the final events have been delivered to the hooks. */
  liveFinish(sessionId: string): Promise<void> {
    const worker = this.worker;
    if (!worker) return Promise.resolve();
    return new Promise<void>((resolve) => {
      this.liveFinalWaiter = { sessionId, resolve };
      worker.postMessage({ type: 'liveFinish', sessionId } satisfies WorkerRequest);
      // Safety net: never hang the caller if the worker died.
      setTimeout(() => {
        if (this.liveFinalWaiter?.sessionId === sessionId) {
          this.liveFinalWaiter.resolve();
          this.liveFinalWaiter = null;
        }
      }, 15_000);
    });
  }

  liveCancel(sessionId: string): void {
    this.worker?.postMessage({ type: 'liveCancel', sessionId } satisfies WorkerRequest);
  }

  /** Re-point live hooks at a session (called after a language switch restarts the session). */
  bindLiveSession(sessionId: string, hooks: { onEvents: (events: LiveEvent[]) => void; onFinal: (events: LiveEvent[]) => void }): void {
    this.liveHooks = { sessionId, ...hooks };
  }

  terminate(): void {
    this.worker?.terminate();
    this.worker = null;
    this.initPromise = null;
    this.info = null;
    this.loaded.clear();
    this.pending.clear();
    this.setState('idle');
  }
}

// ---------------------------------------------------------------------------------------------------------------
// tinylid client
// ---------------------------------------------------------------------------------------------------------------

export interface LidDetection {
  lang: string;
  p: number;
  rc: number;
}

export interface LidProbability {
  lang: string;
  p: number;
}

export class LidClient {
  state: EngineState = 'idle';
  error: string | null = null;
  langs: string[] = [];
  threads = 1;

  private worker: Worker | null = null;
  private initPromise: Promise<void> | null = null;
  private seq = 0;
  private pending = new Map<number, { resolve: (m: LidResponse) => void; reject: (e: Error) => void }>();
  private logListeners = new Set<(level: string, message: string) => void>();

  constructor(private readonly settings: Pick<Settings, 'useThreads' | 'useRelaxedSimd'>) {}

  onLog(cb: (level: string, message: string) => void): () => void {
    this.logListeners.add(cb);
    return () => this.logListeners.delete(cb);
  }

  init(): Promise<void> {
    if (this.initPromise) return this.initPromise;
    this.state = 'loading';
    this.initPromise = (async () => {
      const assets = await loadRuntimeAssets(this.settings, true);
      if (!assets.tinylid) throw new Error('tinylid model asset missing');
      const worker = new Worker(new URL('./lid.worker.ts', import.meta.url), { type: 'module', name: 'goftar-lid' });
      this.worker = worker;
      worker.onmessage = (ev: MessageEvent<LidResponse>) => this.handleMessage(ev.data);
      worker.onerror = (ev) => {
        this.failAll(new Error(ev.message || 'LID worker crashed'));
        this.state = 'error';
        this.error = ev.message || 'LID worker crashed';
      };
      const ready = new Promise<void>((resolve, reject) => {
        this.pending.set(-1, {
          resolve: () => resolve(),
          reject,
        });
      });
      const transfer: Transferable[] = [assets.wasm, assets.vad, assets.tinylid];
      if (assets.wasmMT) transfer.push(assets.wasmMT);
      worker.postMessage(
        {
          type: 'init',
          wasm: assets.wasm,
          wasmMT: assets.wasmMT,
          model: assets.tinylid,
          vad: assets.vad,
          threads: assets.requestedThreads,
          helperSrc: '',
        } satisfies LidRequest,
        transfer,
      );
      await ready;
      this.state = 'ready';
    })().catch((err) => {
      this.error = err instanceof Error ? err.message : String(err);
      this.state = 'error';
      this.initPromise = null;
      throw err;
    });
    return this.initPromise;
  }

  private failAll(err: Error): void {
    const p = this.pending;
    this.pending = new Map();
    for (const [, w] of p) w.reject(err);
  }

  private handleMessage(m: LidResponse): void {
    if (m.type === 'ready') {
      this.langs = m.langs;
      this.threads = m.threads;
      const w = this.pending.get(-1);
      this.pending.delete(-1);
      w?.resolve(m);
      return;
    }
    if (m.type === 'error') {
      const err = new Error(m.message);
      for (const cb of this.logListeners) cb('error', m.message);
      if (m.id !== undefined) {
        const w = this.pending.get(m.id);
        this.pending.delete(m.id);
        w?.reject(err);
      } else {
        // Init failure has no request id: reject the ready waiter so callers fall back instead of hanging.
        const w = this.pending.get(-1);
        if (w) {
          this.pending.delete(-1);
          this.initPromise = null;
          this.state = 'error';
          this.error = m.message;
          w.reject(err);
        }
      }
      return;
    }
    const w = this.pending.get(m.id);
    this.pending.delete(m.id);
    w?.resolve(m);
  }

  /** Which of `candidates` (comma-separated model language codes) is spoken; Silero VAD filters non-speech. */
  detect(pcm: Float32Array, candidates: string): Promise<LidDetection> {
    const worker = this.worker;
    if (!worker) return Promise.reject(new Error('tinylid is not initialized'));
    const id = ++this.seq;
    const buf = pcm.byteOffset === 0 && pcm.buffer.byteLength === pcm.byteLength ? pcm : pcm.slice();
    return new Promise((resolve, reject) => {
      this.pending.set(id, {
        resolve: (m) => {
          if (m.type === 'detected') resolve({ lang: m.lang, p: m.p, rc: m.rc });
          else reject(new Error('unexpected LID response'));
        },
        reject,
      });
      worker.postMessage({ type: 'detect', id, pcm: buf, candidates } satisfies LidRequest, [buf.buffer]);
    });
  }

  /** Raw class probabilities over all tinylid classes. Input should already be speech-only (see speechOnly). */
  probs(pcm: Float32Array): Promise<Float32Array | null> {
    const worker = this.worker;
    if (!worker) return Promise.reject(new Error('tinylid is not initialized'));
    const id = ++this.seq;
    const buf = pcm.byteOffset === 0 && pcm.buffer.byteLength === pcm.byteLength ? pcm : pcm.slice();
    return new Promise((resolve, reject) => {
      this.pending.set(id, {
        resolve: (m) => resolve(m.type === 'probs' ? m.probs : null),
        reject,
      });
      worker.postMessage({ type: 'probs', id, pcm: buf } satisfies LidRequest, [buf.buffer]);
    });
  }

  /** Top-k classes sorted by probability, given raw probabilities. */
  top(probs: Float32Array, k = 5): LidProbability[] {
    const arr: LidProbability[] = [];
    for (let i = 0; i < probs.length && i < this.langs.length; i++) arr.push({ lang: this.langs[i], p: probs[i] });
    arr.sort((a, b) => b.p - a.p);
    return arr.slice(0, k);
  }

  terminate(): void {
    this.worker?.terminate();
    this.worker = null;
    this.initPromise = null;
    this.langs = [];
    this.state = 'idle';
  }
}
