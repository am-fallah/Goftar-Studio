// Resampling to TinyASR's 16 kHz mono float input.
// Same algorithm as the upstream browser demo (web/index.html AudioWorklet): linear interpolation over a 3-tap
// average when downsampling by 2x or more, plain linear interpolation otherwise. Deterministic and dependency-free
// so it can be unit-tested and reused for files.

export const TARGET_RATE = 16_000;

export interface ResamplerOptions {
  fromRate: number;
  toRate?: number;
}

/**
 * Streaming resampler with the exact state machine of the upstream worklet: `push` arbitrary-length blocks and
 * collect output samples; `flush` drains the tail. One instance per audio stream.
 */
export class StreamResampler {
  readonly ratio: number;
  private t = 0;
  private prevSample = 0;
  private prevFiltered = 0;
  private started = false;
  private out: number[] = [];

  constructor(fromRate: number, toRate = TARGET_RATE) {
    if (!(fromRate > 0) || !(toRate > 0)) throw new Error('sample rates must be positive');
    this.ratio = fromRate / toRate;
  }

  /** Feed a block of input samples; returns the output samples produced so far. */
  push(input: Float32Array): Float32Array {
    const n = input.length;
    if (!n) return new Float32Array(0);
    const r = this.ratio;
    const x = new Float32Array(n);
    if (!this.started) {
      this.prevSample = input[0];
      this.started = true;
    }
    for (let j = 0; j < n; j++) {
      const a = j > 0 ? input[j - 1] : this.prevSample;
      const b = input[j];
      const d = j + 1 < n ? input[j + 1] : input[j];
      x[j] = r >= 2 ? (a + b + d) / 3 : b;
    }
    let t = this.t;
    const out = this.out;
    while (t < n - 1) {
      const k = Math.floor(t);
      const f = t - k;
      // k can only be -0? t >= 0 always, so k >= 0; keep the upstream guard semantics.
      const a = k < 0 ? this.prevFiltered : x[k];
      out.push(a + (x[k + 1] - a) * f);
      t += r;
    }
    this.t = t - n;
    this.prevSample = input[n - 1];
    this.prevFiltered = x[n - 1];
    const res = out.length ? Float32Array.from(out) : new Float32Array(0);
    out.length = 0;
    return res;
  }

  /** Drain the last pending sample, if any (call once at end of stream). */
  flush(): Float32Array {
    // The upstream worklet never emits a trailing partial sample; we keep that behaviour so live and file paths agree.
    const res = this.out.length ? Float32Array.from(this.out) : new Float32Array(0);
    this.out.length = 0;
    return res;
  }
}

/**
 * Batch-resample a mono signal to 16 kHz. Uses the streaming algorithm above block by block so results match live
 * capture exactly; for equal rates it returns a copy.
 */
export function resampleTo16k(input: Float32Array, fromRate: number): Float32Array {
  if (fromRate === TARGET_RATE) return input.slice();
  if (!(fromRate > 0)) throw new Error('invalid sample rate');
  const rs = new StreamResampler(fromRate, TARGET_RATE);
  const block = 4096;
  const parts: Float32Array[] = [];
  let total = 0;
  for (let off = 0; off < input.length; off += block) {
    const out = rs.push(input.subarray(off, Math.min(input.length, off + block)));
    if (out.length) {
      parts.push(out);
      total += out.length;
    }
  }
  const tail = rs.flush();
  if (tail.length) {
    parts.push(tail);
    total += tail.length;
  }
  const merged = new Float32Array(total);
  let o = 0;
  for (const p of parts) {
    merged.set(p, o);
    o += p.length;
  }
  return merged;
}

/** Linear interpolation resampler to an arbitrary rate (used by tests and the WAV download path). */
export function resampleLinear(input: Float32Array, fromRate: number, toRate: number): Float32Array {
  if (fromRate === toRate) return input.slice();
  const ratio = fromRate / toRate;
  const outLen = Math.floor(input.length / ratio);
  const out = new Float32Array(outLen);
  for (let i = 0; i < outLen; i++) {
    const src = i * ratio;
    const k = Math.floor(src);
    const f = src - k;
    const a = input[k] ?? 0;
    const b = input[Math.min(input.length - 1, k + 1)] ?? a;
    out[i] = a + (b - a) * f;
  }
  return out;
}

/** RMS of a block in dBFS (used by level meters and speech detection). */
export function dbfs(samples: Float32Array): number {
  let e = 0;
  for (let i = 0; i < samples.length; i++) e += samples[i] * samples[i];
  return 10 * Math.log10(e / Math.max(1, samples.length) + 1e-12);
}

/** Peak absolute amplitude (0..1) of a block. */
export function peak(samples: Float32Array): number {
  let p = 0;
  for (let i = 0; i < samples.length; i++) {
    const a = Math.abs(samples[i]);
    if (a > p) p = a;
  }
  return p;
}
