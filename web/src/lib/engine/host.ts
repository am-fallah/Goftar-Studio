// Instantiates the TinyASR WebAssembly module inside a worker, optionally with helper threads on shared memory.
// This is the upstream approach (web/index.html `instantiate` / helper worker) packaged for Vite module workers.

/* eslint-disable @typescript-eslint/no-explicit-any */
export type WasmExports = Record<string, any>;

export interface EngineInstance {
  ex: WasmExports;
  /** The wasm linear memory (shared when multi-threaded) */
  memory: WebAssembly.Memory;
  /** Total number of threads including the caller */
  threads: number;
  multiThreaded: boolean;
  helpers: Worker[];
  /** Parallel-for trampoline used by the C API (only valid while helpers > 0) */
  parallelFor?: (...args: any[]) => any;
  terminate(): void;
}

const SPIN = 2000; // checks before sleeping (the next step usually comes within microseconds)
const HELPER_STACK = 1 << 20;

export async function instantiateEngine(opts: {
  wasm: ArrayBuffer;
  wasmMT: ArrayBuffer | null;
  threads: number;
  helperSrc: string;
  crossOriginIsolated: boolean;
}): Promise<EngineInstance> {
  const now = () => performance.now() / 1000;
  const wantMT =
    !!opts.wasmMT &&
    opts.threads > 1 &&
    opts.crossOriginIsolated &&
    typeof SharedArrayBuffer === 'function' &&
    typeof Atomics === 'object';

  if (wantMT && opts.wasmMT) {
    const helpers: Worker[] = [];
    let src: string | null = null;
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try {
      const MEM = new WebAssembly.Memory({ initial: 1024, maximum: 16384, shared: true });
      // control block: [0] step, [1] n, [2] next task, [3] helpers done, [4] task, [5] ctx
      const ctl = new Int32Array(new SharedArrayBuffer(64));
      let runTask: ((task: number, ctx: number, i: number) => void) | null = null;
      const parallelFor = (n: number, task: number, ctx: number) => {
        ctl[1] = n;
        ctl[4] = task;
        ctl[5] = ctx;
        Atomics.store(ctl, 2, 0);
        Atomics.store(ctl, 3, 0);
        Atomics.add(ctl, 0, 1);
        Atomics.notify(ctl, 0);
        for (;;) {
          const i = Atomics.add(ctl, 2, 1);
          if (i >= n) break;
          runTask!(task, ctx, i);
        }
        // every helper reports once per step (all of them started before the first): ctx is not used after this returns
        for (let k = 0, done; (done = Atomics.load(ctl, 3)) < helpers.length; k++) {
          if (k > SPIN) Atomics.wait(ctl, 3, done, 1);
        }
      };
      const mod = new WebAssembly.Module(opts.wasmMT);
      const ex: WasmExports = new WebAssembly.Instance(mod, {
        env: { memory: MEM, now, parallel_for: parallelFor },
      }).exports;
      runTask = ex.tinyasr_web_task;
      if (!runTask) throw new Error('not a threaded build');
      const alloc = ex.tinyasr_alloc as (n: number) => number;
      src = URL.createObjectURL(new Blob([opts.helperSrc], { type: 'text/javascript' }));
      await new Promise<void>((resolve, reject) => {
        let up = 0;
        timeout = setTimeout(() => reject(new Error('helper startup timed out')), 10_000);
        for (let k = 1; k < opts.threads; k++) {
          const w = new Worker(src!);
          helpers.push(w);
          const fail = (e: Event) => {
            e.preventDefault?.();
            reject(new Error('helper worker failed to start'));
          };
          w.onerror = fail;
          w.onmessageerror = fail;
          w.onmessage = () => {
            if (++up === opts.threads - 1) resolve();
          };
          w.postMessage({
            mod,
            name: 'tinyasr',
            memory: MEM,
            ctl,
            top: alloc(HELPER_STACK) + HELPER_STACK,
            tls: alloc(ex.__tls_size.value),
            spin: SPIN,
          });
        }
      });
      for (const w of helpers) {
        w.onerror = null;
        w.onmessageerror = null;
        w.onmessage = null;
      }
      clearTimeout(timeout);
      if (src) URL.revokeObjectURL(src);
      return {
        ex,
        memory: MEM,
        threads: helpers.length + 1,
        multiThreaded: true,
        helpers,
        parallelFor,
        terminate() {
          for (const w of helpers) w.terminate();
          helpers.length = 0;
        },
      };
    } catch (err) {
      for (const w of helpers) w.terminate();
      clearTimeout(timeout);
      if (src) URL.revokeObjectURL(src);
      console.warn('tinyasr: multi-threaded start failed, using one thread:', err);
    }
  }

  // Single-thread fallback: plain module with its own (unshared) memory.
  const ex: WasmExports = new WebAssembly.Instance(new WebAssembly.Module(opts.wasm), { env: { now } }).exports;
  const memory: WebAssembly.Memory = ex.memory;
  return {
    ex,
    memory,
    threads: 1,
    multiThreaded: false,
    helpers: [],
    terminate() {},
  };
}
