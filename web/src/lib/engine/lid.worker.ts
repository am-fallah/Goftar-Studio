// tinylid worker: spoken-language identification from the same TinyASR WebAssembly module, in its own memory so it
// can run while recognition is busy. Supports raw class probabilities and candidate-restricted detection with
// Silero VAD (tinylid_detect).

import helperSrc from './helper.js?raw';
import { instantiateEngine, type EngineInstance, type WasmExports } from './host';
import type { LidRequest, LidResponse } from './protocol';

const scope = self as unknown as DedicatedWorkerGlobalScope;
let host: EngineInstance | null = null;
let x: WasmExports | null = null;
let lid = 0;
let nClasses = 0;
let langs: string[] = [];
const decoder = new TextDecoder();
const encoder = new TextEncoder();

function post(msg: LidResponse, transfer?: Transferable[]): void {
  if (transfer && transfer.length) scope.postMessage(msg, transfer);
  else scope.postMessage(msg);
}

function errText(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function mem(): Uint8Array {
  return new Uint8Array(host!.memory.buffer);
}

function readStr(p: number): string {
  if (!p) return '';
  const m = mem();
  let e = p;
  while (m[e]) e++;
  return decoder.decode(m.slice(p, e)); // slice() copies out of shared memory, which TextDecoder rejects
}

scope.onmessage = async (ev: MessageEvent<LidRequest>) => {
  const m = ev.data;
  try {
    if (m.type === 'init') {
      host = await instantiateEngine({
        wasm: m.wasm,
        wasmMT: m.wasmMT,
        threads: m.threads,
        helperSrc,
        crossOriginIsolated: scope.crossOriginIsolated === true,
      });
      x = host.ex;
      const model = new Uint8Array(m.model);
      const p = x.tinylid_alloc(model.length);
      mem().set(model, p);
      lid = x.tinylid_load(p, model.length);
      x.tinylid_dealloc(p, model.length);
      if (!lid) throw new Error('tinylid model rejected (invalid tinylid.bin)');
      const vad = new Uint8Array(m.vad);
      const vp = x.tinylid_alloc(vad.length);
      mem().set(vad, vp);
      const vadOk = x.tinylid_set_vad(lid, vp, vad.length);
      x.tinylid_dealloc(vp, vad.length);
      // tinylid_set_vad returns 0 on success, -1 when the data is not a Silero VAD model.
      if (vadOk !== 0) throw new Error('Silero VAD rejected by tinylid');
      if (host.helpers.length) x.tinylid_set_parallel_for(lid, x.tinyasr_web_parallel_for(), 0, host.helpers.length + 1);
      nClasses = x.tinylid_num_languages(lid);
      langs = [];
      for (let i = 0; i < nClasses; i++) langs.push(readStr(x.tinylid_language(lid, i)));
      post({ type: 'ready', langs, threads: host.threads });
      return;
    }

    if (!x || !lid) throw new Error('tinylid is not initialized');

    if (m.type === 'detect') {
      const pcm = m.pcm;
      const a = x.tinylid_alloc(pcm.length * 4);
      if (!a) throw new Error('out of memory');
      new Float32Array(host!.memory.buffer, a, pcm.length).set(pcm);
      const candBytes = encoder.encode(m.candidates + '\0');
      const c = x.tinylid_alloc(candBytes.length);
      mem().set(candBytes, c);
      const outLang = x.tinylid_alloc(32);
      const outP = x.tinylid_alloc(4);
      mem()[outLang] = 0;
      const rc = x.tinylid_detect(lid, a, pcm.length, c, outLang, 32, outP);
      const lang = readStr(outLang);
      const p = new Float32Array(host!.memory.buffer, outP, 1)[0] || 0;
      x.tinylid_dealloc(a, pcm.length * 4);
      x.tinylid_dealloc(c, candBytes.length);
      x.tinylid_dealloc(outLang, 32);
      x.tinylid_dealloc(outP, 4);
      post({ type: 'detected', id: m.id, lang: rc === 1 ? lang : '', p: rc === 1 ? p : 0, rc });
      return;
    }

    if (m.type === 'probs') {
      const pcm = m.pcm;
      const a = x.tinylid_alloc(pcm.length * 4);
      const o = x.tinylid_alloc(nClasses * 4);
      if (!a || !o) throw new Error('out of memory');
      new Float32Array(host!.memory.buffer, a, pcm.length).set(pcm);
      const predict = host!.helpers.length ? x.tinylid_predict_parallel : x.tinylid_predict;
      const rc = predict(lid, a, pcm.length, 16000, 0, o);
      const probs = rc === 0 ? new Float32Array(host!.memory.buffer, o, nClasses).slice() : null;
      x.tinylid_dealloc(a, pcm.length * 4);
      x.tinylid_dealloc(o, nClasses * 4);
      if (probs) post({ type: 'probs', id: m.id, probs }, [probs.buffer]);
      else post({ type: 'probs', id: m.id, probs: null });
      return;
    }
  } catch (err) {
    post({ type: 'error', id: 'id' in m ? m.id : undefined, message: errText(err) });
  }
};
