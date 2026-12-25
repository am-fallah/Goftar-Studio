// Message protocol between the main thread and the ASR / LID Web Workers.

/** Word (or formatting token) as emitted by TinyASR. Times in seconds. */
export interface AsrWord {
  text: string;
  start: number;
  end: number;
  join?: boolean;
}

export type LiveEvent =
  | { type: 'commit'; words: AsrWord[] }
  | { type: 'replace'; words: AsrWord[] }
  | { type: 'partial'; open: AsrWord[]; tail: AsrWord[] }
  | { type: 'eou'; text?: string };

export type WorkerRequest =
  | {
      type: 'init';
      wasm: ArrayBuffer;
      wasmMT: ArrayBuffer | null;
      vad: ArrayBuffer;
      para: ArrayBuffer | null;
      threads: number;
      helperSrc: string;
      maxModels: number;
    }
  | { type: 'setLimits'; maxModels: number }
  | { type: 'loadModel'; reqId: number; modelId: string; file: string; buf: ArrayBuffer }
  | { type: 'unloadModel'; reqId: number; modelId: string }
  | { type: 'fileStart'; jobId: string; modelId: string; lang: string; beam: number; hints?: string; totalSamples: number }
  | { type: 'filePush'; jobId: string; pcm: Float32Array }
  | { type: 'fileFinish'; jobId: string }
  | { type: 'fileCancel'; jobId: string }
  | { type: 'liveStart'; sessionId: string; modelId: string; lang: string; beam: number; lowCpu: boolean; hints?: string; replay?: Float32Array[] }
  | { type: 'livePush'; sessionId: string; pcm: Float32Array }
  | { type: 'liveFinish'; sessionId: string }
  | { type: 'liveCancel'; sessionId: string };

export interface FilePieceMeta {
  position: number;
  progress: number;
  lang: string;
  rtf: number;
}

export type WorkerResponse =
  | { type: 'ready'; threads: number; multiThreaded: boolean }
  | { type: 'modelLoaded'; reqId: number; modelId: string; ms: number; evicted: string[] }
  | { type: 'modelUnloaded'; reqId: number; modelId: string }
  | { type: 'filePieces'; jobId: string; pieces: AsrWord[][]; meta: FilePieceMeta }
  | { type: 'fileDone'; jobId: string; pieces: AsrWord[][]; lang: string; rtf: number; inferenceMs: number; totalPieces: number }
  | { type: 'fileCancelled'; jobId: string }
  | { type: 'liveEvents'; sessionId: string; events: LiveEvent[]; reset?: boolean; final?: boolean; lang?: string }
  | { type: 'liveCancelled'; sessionId: string }
  | { type: 'error'; reqId?: number; jobId?: string; sessionId?: string; message: string; fatal?: boolean }
  | { type: 'log'; level: 'info' | 'warn' | 'error'; message: string };

export type WorkerRequestType = WorkerRequest['type'];

export type LidRequest =
  | { type: 'init'; wasm: ArrayBuffer; wasmMT: ArrayBuffer | null; model: ArrayBuffer; vad: ArrayBuffer; threads: number; helperSrc: string }
  | { type: 'detect'; id: number; pcm: Float32Array; candidates: string }
  | { type: 'probs'; id: number; pcm: Float32Array };

export type LidResponse =
  | { type: 'ready'; langs: string[]; threads: number }
  | { type: 'detected'; id: number; lang: string; p: number; rc: number }
  | { type: 'probs'; id: number; probs: Float32Array | null }
  | { type: 'error'; id?: number; message: string };

/** Audio chunk size pushed into the file API (5 s @ 16 kHz) — bounds worker memory and makes cancellation responsive. */
export const FILE_CHUNK_SAMPLES = 80_000;
export const SAMPLE_RATE = 16_000;

/** How many models the worker keeps loaded by default (LRU). */
export const DEFAULT_MAX_MODELS = 2;
