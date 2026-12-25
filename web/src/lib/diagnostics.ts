// Capability detection, an in-memory event log for diagnostics, and the copyable diagnostics report.

import { estimateStorage } from './models/store';

export interface LogEntry {
  t: number;
  source: string;
  level: 'info' | 'warn' | 'error';
  message: string;
}

const MAX_LOGS = 300;
const logs: LogEntry[] = [];
const logSubs = new Set<() => void>();

export function addLog(source: string, level: LogEntry['level'], message: string): void {
  logs.push({ t: Date.now(), source, level, message });
  if (logs.length > MAX_LOGS) logs.splice(0, logs.length - MAX_LOGS);
  for (const cb of logSubs) cb();
}

export function getLogs(): readonly LogEntry[] {
  return logs;
}

export function subscribeLogs(cb: () => void): () => void {
  logSubs.add(cb);
  return () => logSubs.delete(cb);
}

export interface Capabilities {
  crossOriginIsolated: boolean;
  sharedArrayBuffer: boolean;
  threads: number | null;
  wasm: boolean;
  wasmSimd: boolean;
  wasmRelaxedSimd: boolean;
  wasmThreads: boolean;
  audioWorklet: boolean;
  webAudio: boolean;
  offscreenCanvas: boolean;
  mediaRecorder: boolean;
  indexedDb: boolean;
  opfs: boolean;
  cacheStorage: boolean;
  serviceWorker: boolean;
  serviceWorkerControlled: boolean;
  decompressionStream: boolean;
  storageManager: boolean;
  persisted: boolean | null;
  usage: number;
  quota: number;
  hardwareConcurrency: number;
  deviceMemory: number | null;
  userAgent: string;
  platform: string;
  online: boolean;
  origin: string;
}

let relaxedProbeCache: boolean | null = null;

/** Probe the browser's WASM feature set with tiny modules (cached after first call). */
export function probeWasm(): { wasm: boolean; simd: boolean; relaxedSimd: boolean; threads: boolean } {
  let wasm = false;
  let simd = false;
  let relaxedSimd = false;
  let threads = false;
  try {
    wasm = typeof WebAssembly === 'object' && typeof WebAssembly.instantiate === 'function';
  } catch {
    wasm = false;
  }
  if (!wasm) return { wasm, simd, relaxedSimd, threads };
  const z = new Array(16).fill(0);
  // () -> v128 returning v128.const 0 (baseline SIMD)
  simd = WebAssembly.validate(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 22, 1, 20, 0, 0xfd, 0x0c, ...z, 0x0b]));
  // () -> v128 returning i8x16.relaxed_swizzle(zero, zero); rejected by engines without relaxed SIMD.
  relaxedSimd = WebAssembly.validate(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 43, 1, 41, 0, 0xfd, 0x0c, ...z, 0xfd, 0x0c, ...z, 0xfd, 0x80, 0x02, 0x0b]));
  if (relaxedProbeCache === null) relaxedProbeCache = relaxedSimd;
  // Threads: a module declaring a shared memory (flags 0x03 = shared + maximum).
  try {
    const mod = new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 5, 4, 1, 3, 1, 2]));
    threads = WebAssembly.Module.imports(mod).length === 0 && typeof SharedArrayBuffer === 'function';
  } catch {
    threads = false;
  }
  return { wasm, simd, relaxedSimd: relaxedSimd && relaxedProbeCache, threads };
}

export async function detectCapabilities(): Promise<Capabilities> {
  const nav = navigator as Navigator & { deviceMemory?: number };
  const w = probeWasm();
  let opfs = false;
  try {
    opfs = typeof navigator.storage?.getDirectory === 'function';
  } catch {
    opfs = false;
  }
  let persisted: boolean | null = null;
  let usage = 0;
  let quota = 0;
  try {
    const est = await estimateStorage();
    if (est.supported) {
      persisted = est.persisted;
      usage = est.usage;
      quota = est.quota;
    }
  } catch {
    /* ignore */
  }
  const audioWorklet = typeof AudioContext !== 'undefined' && 'audioWorklet' in AudioContext.prototype;
  return {
    crossOriginIsolated: typeof globalThis.crossOriginIsolated !== 'undefined' && globalThis.crossOriginIsolated === true,
    sharedArrayBuffer: typeof SharedArrayBuffer === 'function',
    threads: w.threads && globalThis.crossOriginIsolated === true ? Math.min(4, Math.max(1, navigator.hardwareConcurrency || 1)) : 1,
    wasm: w.wasm,
    wasmSimd: w.simd,
    wasmRelaxedSimd: w.relaxedSimd,
    wasmThreads: w.threads,
    audioWorklet,
    webAudio: typeof AudioContext !== 'undefined' && typeof OfflineAudioContext !== 'undefined',
    offscreenCanvas: typeof OffscreenCanvas !== 'undefined',
    mediaRecorder: typeof MediaRecorder !== 'undefined',
    indexedDb: typeof indexedDB !== 'undefined',
    opfs,
    cacheStorage: typeof caches !== 'undefined',
    serviceWorker: typeof navigator.serviceWorker !== 'undefined',
    serviceWorkerControlled: typeof navigator.serviceWorker !== 'undefined' && !!navigator.serviceWorker.controller,
    decompressionStream: typeof DecompressionStream !== 'undefined',
    storageManager: typeof navigator.storage?.estimate === 'function',
    persisted,
    usage,
    quota,
    hardwareConcurrency: navigator.hardwareConcurrency || 0,
    deviceMemory: typeof nav.deviceMemory === 'number' ? nav.deviceMemory : null,
    userAgent: navigator.userAgent,
    platform: (navigator as Navigator & { userAgentData?: { platform?: string } }).userAgentData?.platform || navigator.platform || '',
    online: typeof navigator.onLine === 'boolean' ? navigator.onLine : true,
    origin: location.origin,
  };
}

export function formatDiagnosticsReport(extra: { engine?: string; appVersion: string; upstreamCommit: string; caps: Capabilities | null }): string {
  const c = extra.caps;
  const lines: string[] = [];
  lines.push(`Goftar Studio ${extra.appVersion} — diagnostics report`);
  lines.push(`Generated: ${new Date().toISOString()}`);
  lines.push(`Upstream: dkaraush/tinyasr @ ${extra.upstreamCommit}`);
  lines.push(`User agent: ${c?.userAgent ?? navigator.userAgent}`);
  lines.push(`Platform: ${c?.platform ?? ''} · cores: ${c?.hardwareConcurrency ?? '?'} · deviceMemory: ${c?.deviceMemory ?? 'n/a'} GB`);
  lines.push(`Engine: ${extra.engine ?? 'not started'}`);
  if (c) {
    lines.push(
      `Caps: crossOriginIsolated=${c.crossOriginIsolated} sab=${c.sharedArrayBuffer} threads=${c.threads} wasm=${c.wasm} simd=${c.wasmSimd} relaxedSimd=${c.wasmRelaxedSimd} audioWorklet=${c.audioWorklet} webAudio=${c.webAudio} indexedDb=${c.indexedDb} opfs=${c.opfs} sw=${c.serviceWorker}/${c.serviceWorkerControlled} persisted=${c.persisted} storage=${c.usage}/${c.quota}`,
    );
  }
  lines.push('');
  lines.push('Recent events (newest last):');
  for (const l of logs.slice(-60)) {
    lines.push(`${new Date(l.t).toISOString()} [${l.source}/${l.level}] ${l.message}`);
  }
  return lines.join('\n');
}
