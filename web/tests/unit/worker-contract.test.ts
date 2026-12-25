// Unit tests: worker message contracts (main-thread clients ↔ ASR/LID workers) with an in-process fake worker,
// plus live-event aggregation and LID ranking helpers.

import { describe, expect, it, vi } from 'vitest';
import { EngineClient, LidClient, type FileResult } from '../../src/lib/engine/client';
import {
  DEFAULT_MAX_MODELS,
  FILE_CHUNK_SAMPLES,
  SAMPLE_RATE,
  type AsrWord,
  type LidRequest,
  type LidResponse,
  type LiveEvent,
  type WorkerRequest,
  type WorkerResponse,
} from '../../src/lib/engine/protocol';
import { LID_AT, LID_MOVE, applyLiveEvents, flattenLiveWords, rankClassProbs, sampleForLid, type LiveWords } from '../../src/lib/asr/service';

type AnyRequest = WorkerRequest | LidRequest;
type AnyResponse = WorkerResponse | LidResponse;

/** In-process stand-in for a DedicatedWorker: records posts and lets the test deliver worker → main messages. */
class FakeWorker {
  posted: Array<{ msg: AnyRequest; transfer?: Transferable[] }> = [];
  terminated = false;
  onmessage: ((ev: { data: AnyResponse }) => void) | null = null;
  onerror: ((ev: { message: string }) => void) | null = null;
  onmessageerror: (() => void) | null = null;
  postMessage(msg: AnyRequest, transfer?: Transferable[]): void {
    this.posted.push({ msg, transfer });
  }
  terminate(): void {
    this.terminated = true;
  }
  reply(data: AnyResponse): void {
    // Deliver synchronously; the client must have registered its waiter before posting (it does).
    this.onmessage?.({ data });
  }
  types(): string[] {
    return this.posted.map((p) => p.msg.type);
  }
}

const tick = (): Promise<void> => new Promise((r) => setTimeout(r, 0));

/** Attach a fake worker to a client, wiring the worker → client message path like `init()` does. */
function withWorker(client: EngineClient | LidClient, fake: FakeWorker): void {
  (client as unknown as { worker: FakeWorker }).worker = fake;
  fake.onmessage = (ev) => (client as unknown as { handleMessage(m: AnyResponse): void }).handleMessage(ev.data);
}

const closeTo = (got: Float32Array | number[], want: number[]): void => {
  expect(got.length).toBe(want.length);
  for (let i = 0; i < want.length; i++) expect(got[i], `sample ${i}`).toBeCloseTo(want[i], 5);
};

const word = (text: string, start: number, end: number): AsrWord => ({ text, start, end });

describe('protocol constants', () => {
  it('pins the chunk size, sample rate and default LRU size', () => {
    expect(SAMPLE_RATE).toBe(16_000);
    expect(FILE_CHUNK_SAMPLES).toBe(80_000);
    expect(DEFAULT_MAX_MODELS).toBe(2);
  });

  it('live language-detection schedule matches the upstream thresholds', () => {
    expect(LID_AT).toEqual([[1, 0.85], [2, 0.75], [5, 0.6], [10, 0.6], [20, 0.6]]);
    expect(LID_MOVE).toBe(0.4);
  });
});

describe('EngineClient model loading contract', () => {
  const newClient = (): { client: EngineClient; fake: FakeWorker } => {
    const client = new EngineClient({ useThreads: false, useRelaxedSimd: false, maxLoadedModels: 2 });
    const fake = new FakeWorker();
    withWorker(client, fake);
    return { client, fake };
  };

  it('rejects without a worker', async () => {
    const client = new EngineClient({ useThreads: false, useRelaxedSimd: false, maxLoadedModels: 2 });
    await expect(client.loadModel('fa', new ArrayBuffer(8))).rejects.toThrow(/not initialized/);
    await expect(client.transcribeFile({ modelId: 'fa', lang: 'fa', beam: 1, totalSamples: 0 }, [])).rejects.toThrow(/not initialized/);
  });

  it('sends loadModel with a request id, transfers the buffer and tracks LRU evictions', async () => {
    const { client, fake } = newClient();
    const buf = new ArrayBuffer(16);
    const p = client.loadModel('fa', buf);
    expect(fake.posted).toHaveLength(1);
    const msg = fake.posted[0].msg as Extract<WorkerRequest, { type: 'loadModel' }>;
    expect(msg).toMatchObject({ type: 'loadModel', modelId: 'fa', file: 'fa.tzf' });
    expect(typeof msg.reqId).toBe('number');
    expect(fake.posted[0].transfer).toContain(buf);
    fake.reply({ type: 'modelLoaded', reqId: msg.reqId, modelId: 'fa', ms: 120, evicted: ['ru'] });
    await expect(p).resolves.toEqual({ ms: 120, evicted: ['ru'] });
    expect([...client.loaded]).toEqual(['fa']);
    expect(client.loaded.has('ru')).toBe(false);
  });

  it('unloads models, sets limits and tracks loaded state', async () => {
    const { client, fake } = newClient();
    client.setLimits(3);
    expect(fake.posted[0].msg).toEqual({ type: 'setLimits', maxModels: 3 });
    (client.loaded as Set<string>).add('fa');
    const p = client.unloadModel('fa');
    const msg = fake.posted[1].msg as Extract<WorkerRequest, { type: 'unloadModel' }>;
    expect(msg.type).toBe('unloadModel');
    fake.reply({ type: 'modelUnloaded', reqId: msg.reqId, modelId: 'fa' });
    await p;
    expect(client.loaded.has('fa')).toBe(false);
  });

  it('turn a worker request error into a rejected promise', async () => {
    const { client, fake } = newClient();
    const p = client.loadModel('xx', new ArrayBuffer(4));
    const msg = fake.posted[0].msg as Extract<WorkerRequest, { type: 'loadModel' }>;
    fake.reply({ type: 'error', reqId: msg.reqId, message: 'could not load xx.tzf' });
    await expect(p).rejects.toThrow('could not load xx.tzf');
  });

  it('rejects the pending ready waiter when init fails without a request id (never hangs)', async () => {
    const { client } = newClient();
    const reject = vi.fn();
    (client as unknown as { pending: Map<number, { resolve: () => void; reject: (e: Error) => void }> }).pending.set(-1, { resolve: vi.fn(), reject });
    const logs: string[] = [];
    client.onLog((lvl, m) => logs.push(`${lvl}:${m}`));
    client.handleMessage({ type: 'error', message: 'wasm compile failed' });
    expect(reject).toHaveBeenCalledTimes(1);
    expect(reject.mock.calls[0][0]).toBeInstanceOf(Error);
    expect(client.state).toBe('error');
    expect(client.error).toBe('wasm compile failed');
    expect(logs).toContain('error:wasm compile failed');
  });
});

describe('EngineClient file transcription contract (back-pressure + cancellation)', () => {
  const newClient = (): { client: EngineClient; fake: FakeWorker } => {
    const client = new EngineClient({ useThreads: false, useRelaxedSimd: false, maxLoadedModels: 2 });
    const fake = new FakeWorker();
    withWorker(client, fake);
    return { client, fake };
  };
  const opts = { jobId: 'j1', modelId: 'fa', lang: 'fa', beam: 2, hints: 'تست', totalSamples: 8 };
  const meta = (progress: number) => ({ position: progress * 0.8, progress, lang: 'fa', rtf: 0.1 });

  it('pushes one chunk at a time, waits for each ack, collects streaming pieces and finishes', async () => {
    const { client, fake } = newClient();
    const chunks = [new Float32Array([1, 2, 3, 4]), new Float32Array([5, 6, 7, 8])];
    const onPieces = vi.fn();
    const onProgress = vi.fn();
    const p = client.transcribeFile(opts, chunks, { onPieces, onProgress });

    expect(fake.types()).toEqual(['fileStart']);
    expect(fake.posted[0].msg).toMatchObject({ type: 'fileStart', jobId: 'j1', modelId: 'fa', lang: 'fa', beam: 2, hints: 'تست', totalSamples: 8 });

    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush']);
    const push1 = fake.posted[1].msg as Extract<WorkerRequest, { type: 'filePush' }>;
    expect(Array.from(push1.pcm)).toEqual([1, 2, 3, 4]);
    expect(fake.posted[1].transfer).toEqual([push1.pcm.buffer]);
    // no second chunk until the worker acknowledges the first
    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush']);

    fake.reply({ type: 'filePieces', jobId: 'j1', pieces: [[word('سلام', 0, 0.4)]], meta: meta(0.5) });
    expect(onPieces).toHaveBeenCalledWith([[word('سلام', 0, 0.4)]], meta(0.5));
    expect(onProgress).toHaveBeenCalledWith(meta(0.5));

    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush', 'filePush']);
    const push2 = fake.posted[2].msg as Extract<WorkerRequest, { type: 'filePush' }>;
    expect(Array.from(push2.pcm)).toEqual([5, 6, 7, 8]);

    fake.reply({ type: 'filePieces', jobId: 'j1', pieces: [], meta: meta(1) });
    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush', 'filePush', 'fileFinish']);

    fake.reply({
      type: 'fileDone',
      jobId: 'j1',
      pieces: [[word('دنیا', 0.4, 0.8)]],
      lang: 'fa',
      rtf: 0.1,
      inferenceMs: 80,
      totalPieces: 2,
    });
    const res: FileResult = await p;
    expect(res).toMatchObject({ jobId: 'j1', lang: 'fa', rtf: 0.1, inferenceMs: 80 });
    expect(res.pieces).toEqual([[word('سلام', 0, 0.4)], [word('دنیا', 0.4, 0.8)]]);
    expect(onPieces).toHaveBeenCalledTimes(2);
    expect(fake.types()).not.toContain('fileCancel');
  });

  it('sends fileCancel and rejects with AbortError when aborted while waiting for an ack', async () => {
    const { client, fake } = newClient();
    const abort = new AbortController();
    const chunks = [new Float32Array([1, 2]), new Float32Array([3, 4])];
    const p = client.transcribeFile({ ...opts, signal: abort.signal }, chunks);
    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush']);
    abort.abort();
    await expect(p).rejects.toMatchObject({ name: 'AbortError' });
    expect(fake.types()).toEqual(['fileStart', 'filePush', 'fileCancel']);
    expect(fake.posted[2].msg).toEqual({ type: 'fileCancel', jobId: 'j1' });
  });

  it('rejects immediately for an already-aborted signal without posting anything', async () => {
    const { client, fake } = newClient();
    const abort = new AbortController();
    abort.abort();
    await expect(client.transcribeFile({ ...opts, signal: abort.signal }, [new Float32Array([1])])).rejects.toMatchObject({ name: 'AbortError' });
    expect(fake.posted).toHaveLength(0);
  });

  it('rejects when the worker reports a job error mid-stream and frees the job', async () => {
    const { client, fake } = newClient();
    const p = client.transcribeFile(opts, [new Float32Array([1, 2]), new Float32Array([3, 4])]);
    await tick();
    fake.reply({ type: 'error', jobId: 'j1', message: 'tinyasr_file_push failed' });
    await expect(p).rejects.toThrow('tinyasr_file_push failed');
    expect(fake.types()).toEqual(['fileStart', 'filePush', 'fileCancel']);
  });

  it('rejects when the worker reports an error while finalizing', async () => {
    const { client, fake } = newClient();
    const p = client.transcribeFile(opts, [new Float32Array([1, 2])]);
    await tick();
    fake.reply({ type: 'filePieces', jobId: 'j1', pieces: [], meta: meta(1) });
    await tick();
    expect(fake.types()).toEqual(['fileStart', 'filePush', 'fileFinish']);
    fake.reply({ type: 'error', jobId: 'j1', message: 'file_finish failed' });
    await expect(p).rejects.toThrow('file_finish failed');
    expect(fake.types()).toContain('fileCancel');
  });

  it('ignores progress messages for other jobs', async () => {
    const { client, fake } = newClient();
    const onPieces = vi.fn();
    const p = client.transcribeFile(opts, [new Float32Array([1, 2])], { onPieces });
    await tick();
    fake.reply({ type: 'filePieces', jobId: 'other', pieces: [[word('x', 0, 1)]], meta: meta(0.1) });
    expect(onPieces).not.toHaveBeenCalled();
    fake.reply({ type: 'filePieces', jobId: 'j1', pieces: [], meta: meta(1) });
    await tick();
    fake.reply({ type: 'fileDone', jobId: 'j1', pieces: [], lang: 'fa', rtf: 0.2, inferenceMs: 5, totalPieces: 0 });
    await expect(p).resolves.toMatchObject({ jobId: 'j1' });
  });
});

describe('EngineClient live session contract', () => {
  const newClient = (): { client: EngineClient; fake: FakeWorker } => {
    const client = new EngineClient({ useThreads: false, useRelaxedSimd: false, maxLoadedModels: 2 });
    const fake = new FakeWorker();
    withWorker(client, fake);
    return { client, fake };
  };

  it('liveStart copies replay chunks (caller keeps ownership) and resolves with the reset events', async () => {
    const { client, fake } = newClient();
    const original = new Float32Array([0.1, 0.2, 0.3]);
    const resetEvents: LiveEvent[] = [{ type: 'commit', words: [word('سلام', 0, 0.3)] }];
    const p = client.liveStart({ sessionId: 's1', modelId: 'fa', lang: 'fa', beam: 1, lowCpu: true, hints: 'سلام', replay: [original] });
    expect(fake.types()).toEqual(['liveStart']);
    const msg = fake.posted[0].msg as Extract<WorkerRequest, { type: 'liveStart' }>;
    expect(msg).toMatchObject({ type: 'liveStart', sessionId: 's1', modelId: 'fa', lang: 'fa', beam: 1, lowCpu: true, hints: 'سلام' });
    expect(msg.replay).toHaveLength(1);
    expect(msg.replay![0]).not.toBe(original);
    closeTo(msg.replay![0], [0.1, 0.2, 0.3]);
    closeTo(original, [0.1, 0.2, 0.3]); // caller's chunk was not transferred
    expect(fake.posted[0].transfer).toEqual([msg.replay![0].buffer]);
    fake.reply({ type: 'liveEvents', sessionId: 's1', events: resetEvents, reset: true });
    await expect(p).resolves.toEqual(resetEvents);
  });

  it('routes streaming events to the bound hooks and resolves liveFinish on the final event', async () => {
    const { client, fake } = newClient();
    const onEvents = vi.fn();
    const onFinal = vi.fn();
    const start = client.liveStart({ sessionId: 's2', modelId: 'fa', lang: 'fa', beam: 1, lowCpu: true });
    fake.reply({ type: 'liveEvents', sessionId: 's2', events: [], reset: true });
    await start;
    client.bindLiveSession('s2', { onEvents, onFinal });
    const pcm = new Float32Array([0.5, 0.5]);
    client.livePush('s2', pcm);
    const push = fake.posted[1].msg as Extract<WorkerRequest, { type: 'livePush' }>;
    expect(push.type).toBe('livePush');
    expect(push.sessionId).toBe('s2');
    closeTo(push.pcm, [0.5, 0.5]);
    const partial: LiveEvent[] = [{ type: 'partial', open: [word('می', 0, 0.2)], tail: [] }];
    fake.reply({ type: 'liveEvents', sessionId: 's2', events: partial });
    expect(onEvents).toHaveBeenCalledWith(partial);
    // events for a different session are ignored
    fake.reply({ type: 'liveEvents', sessionId: 'other', events: [{ type: 'eou' }] });
    expect(onEvents).toHaveBeenCalledTimes(1);

    const fin = client.liveFinish('s2');
    expect(fake.types().at(-1)).toBe('liveFinish');
    const finalEvents: LiveEvent[] = [{ type: 'commit', words: [word('میروم', 0, 0.5)] }];
    fake.reply({ type: 'liveEvents', sessionId: 's2', events: finalEvents, final: true, lang: 'fa' });
    await fin;
    expect(onFinal).toHaveBeenCalledWith(finalEvents);

    client.liveCancel('s2');
    expect(fake.posted.at(-1)!.msg).toEqual({ type: 'liveCancel', sessionId: 's2' });
  });

  it('rejects liveStart when the worker reports an error for that session', async () => {
    const { client, fake } = newClient();
    const p = client.liveStart({ sessionId: 's3', modelId: 'fa', lang: 'fa', beam: 1, lowCpu: true });
    fake.reply({ type: 'error', sessionId: 's3', message: 'model not loaded' });
    await expect(p).rejects.toThrow('model not loaded');
  });

  it('terminate() terminates the worker and resets state', () => {
    const { client, fake } = newClient();
    client.terminate();
    expect(fake.terminated).toBe(true);
    expect(client.state).toBe('idle');
    expect(client.info).toBeNull();
  });
});

describe('LidClient contract', () => {
  const newLid = (): { lid: LidClient; fake: FakeWorker } => {
    const lid = new LidClient({ useThreads: false, useRelaxedSimd: false });
    const fake = new FakeWorker();
    withWorker(lid, fake);
    lid.langs = ['fa', 'en', 'ar'];
    return { lid, fake };
  };

  it('detect() posts candidates and maps the detected response', async () => {
    const { lid, fake } = newLid();
    const pcm = new Float32Array([0.1, 0.2]);
    const p = lid.detect(pcm, 'fa,en');
    const msg = fake.posted[0].msg as unknown as { type: string; id: number; pcm: Float32Array; candidates: string };
    expect(msg.type).toBe('detect');
    expect(msg.candidates).toBe('fa,en');
    closeTo(msg.pcm, [0.1, 0.2]);
    expect(fake.posted[0].transfer).toEqual([msg.pcm.buffer]);
    fake.reply({ type: 'detected', id: msg.id, lang: 'fa', p: 0.82, rc: 1 });
    await expect(p).resolves.toEqual({ lang: 'fa', p: 0.82, rc: 1 });
  });

  it('probs() posts without candidates and resolves the probability vector', async () => {
    const { lid, fake } = newLid();
    const p = lid.probs(new Float32Array([1, 0]));
    const msg = fake.posted[0].msg as unknown as { type: string; id: number };
    expect(msg.type).toBe('probs');
    const probs = new Float32Array([0.6, 0.3, 0.1]);
    fake.reply({ type: 'probs', id: msg.id, probs });
    const got = await p;
    expect(got).toBeInstanceOf(Float32Array);
    closeTo(got!, [0.6, 0.3, 0.1]);
  });

  it('top() ranks language classes by probability', () => {
    const { lid } = newLid();
    const top = lid.top(new Float32Array([0.1, 0.7, 0.2]), 2);
    expect(top.map((t) => t.lang)).toEqual(['en', 'ar']);
    expect(top[0].p).toBeCloseTo(0.7, 5);
    expect(top[1].p).toBeCloseTo(0.2, 5);
    const one = lid.top(new Float32Array([0.1]), 5);
    expect(one).toHaveLength(1);
    expect(one[0].lang).toBe('fa');
    expect(one[0].p).toBeCloseTo(0.1, 5);
  });

  it('reports errors for a pending request id and for a failed init without one', async () => {
    const { lid, fake } = newLid();
    const p = lid.detect(new Float32Array([1]), 'fa');
    const msg = fake.posted[0].msg as unknown as { id: number };
    fake.reply({ type: 'error', id: msg.id, message: 'lid failed' });
    await expect(p).rejects.toThrow('lid failed');

    const reject = vi.fn();
    (lid as unknown as { pending: Map<number, { resolve: () => void; reject: (e: Error) => void }> }).pending.set(-1, { resolve: vi.fn(), reject });
    fake.reply({ type: 'error', message: 'bad vad' });
    expect(reject).toHaveBeenCalledTimes(1);
    expect(lid.state).toBe('error');
  });

  it('rejects without a worker and terminate() clears state', async () => {
    const lid = new LidClient({ useThreads: false, useRelaxedSimd: false });
    await expect(lid.detect(new Float32Array([1]), 'fa')).rejects.toThrow(/not initialized/);
    await expect(lid.probs(new Float32Array([1]))).rejects.toThrow(/not initialized/);
    const { lid: l2, fake } = newLid();
    l2.terminate();
    expect(fake.terminated).toBe(true);
    expect(l2.langs).toEqual([]);
    expect(l2.state).toBe('idle');
  });
});

describe('live event aggregation (mirrors upstream event semantics)', () => {
  const empty: LiveWords = { paras: [], open: [], tail: [] };
  const a = word('سلام', 0, 0.3);
  const b = word('دنیا', 0.3, 0.6);
  const c = word('خوبی؟', 0.6, 0.9);

  it('commit appends to the current paragraph and clears partial words', () => {
    let st = applyLiveEvents(empty, [{ type: 'partial', open: [a], tail: [] }], true);
    expect(st).toEqual({ paras: [], open: [a], tail: [] });
    st = applyLiveEvents(st, [{ type: 'commit', words: [a] }]);
    expect(st).toEqual({ paras: [[a]], open: [], tail: [] });
    st = applyLiveEvents(st, [{ type: 'commit', words: [b] }]);
    expect(st.paras).toEqual([[a, b]]);
  });

  it('replace swaps the whole current paragraph and can be reset', () => {
    const prev: LiveWords = { paras: [[a, b]], open: [c], tail: [] };
    const st = applyLiveEvents(prev, [{ type: 'replace', words: [c] }]);
    expect(st).toEqual({ paras: [[c]], open: [], tail: [] });
    const wiped = applyLiveEvents(prev, [{ type: 'replace', words: [a] }], true);
    expect(wiped).toEqual({ paras: [[a]], open: [], tail: [] });
  });

  it('partial updates open/tail words; unsupported events (eou) are ignored', () => {
    const st = applyLiveEvents(empty, [
      { type: 'partial', open: [a], tail: [b] },
      { type: 'eou', text: 'x' },
    ]);
    expect(st).toEqual({ paras: [], open: [a], tail: [b] });
    const st2 = applyLiveEvents(st, [{ type: 'partial', open: [c], tail: [] }]);
    expect(st2.open).toEqual([c]);
    expect(st2.tail).toEqual([]);
  });

  it('flattenLiveWords appends open/tail only when requested', () => {
    const st: LiveWords = { paras: [[a]], open: [b], tail: [c] };
    expect(flattenLiveWords(st)).toEqual([a, b, c]);
    expect(flattenLiveWords(st, false)).toEqual([a]);
  });
});

describe('LID ranking helpers', () => {
  it('rankClassProbs restricts raw probabilities to candidate languages and ranks them', () => {
    const lid = { langs: ['fa', 'en', 'ru', 'uz', 'ar'] } as unknown as LidClient;
    const probs = new Float32Array([0.5, 0.2, 0.1, 0.15, 0.05]);
    const ranked = rankClassProbs(lid, probs, ['fa', 'en', 'ru', 'uz-Cyrl']);
    expect(ranked.map((r) => r.lang)).toEqual(['fa', 'en', 'uz-Cyrl', 'ru']);
    closeTo(ranked.map((r) => r.p), [0.5, 0.2, 0.15, 0.1]);
  });

  it('rankClassProbs ignores zero/NaN probabilities and languages without candidates', () => {
    const lid = { langs: ['fa', 'en', 'ar'] } as unknown as LidClient;
    const ranked = rankClassProbs(lid, new Float32Array([0, Number.NaN, 0.9]), ['fa', 'en']);
    expect(ranked).toEqual([]);
  });

  it('sampleForLid concatenates at most maxSec seconds across chunks', () => {
    const a = new Float32Array(16_000 * 60).fill(1);
    const b = new Float32Array(16_000 * 60).fill(2);
    const s = sampleForLid([a, b], 90);
    expect(s.length).toBe(16_000 * 90);
    expect(s[0]).toBe(1);
    expect(s[16_000 * 60]).toBe(2);
    expect(sampleForLid([new Float32Array(160)], 90).length).toBe(160);
    expect(sampleForLid([], 90).length).toBe(0);
  });
});
