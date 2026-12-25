// Lightweight energy-based speech trimming ("speechOnly") used before tinylid, mirroring the upstream demo:
// 30 ms frames louder than the noise floor (+12 dB, at least -55 dBFS), padded by 200 ms on each side.
// It never modifies the audio used for recognition; it only selects what the language identifier hears.

export const SPEECH_FRAME = 480; // 30 ms @ 16 kHz

export function speechOnly(a: Float32Array, frameLen = SPEECH_FRAME): Float32Array {
  const hop = frameLen;
  const nf = Math.floor(a.length / hop);
  if (!nf) return a.subarray(0, 0);
  const db = new Float32Array(nf);
  for (let f = 0; f < nf; f++) {
    let e = 0;
    for (let i = f * hop; i < (f + 1) * hop; i++) e += a[i] * a[i];
    db[f] = 10 * Math.log10(e / hop + 1e-12);
  }
  const sorted = Float32Array.from(db).sort();
  const floor = sorted[Math.floor(nf * 0.1)];
  const thr = Math.max(floor + 12, -55);
  const pad = Math.round(0.2 / 0.03);
  const keep = new Uint8Array(nf);
  for (let f = 0; f < nf; f++) {
    if (db[f] > thr) {
      const lo = Math.max(0, f - pad);
      const hi = Math.min(nf - 1, f + pad);
      for (let g = lo; g <= hi; g++) keep[g] = 1;
    }
  }
  let frames = 0;
  for (let f = 0; f < nf; f++) frames += keep[f];
  const out = new Float32Array(frames * hop);
  let o = 0;
  for (let f = 0; f < nf; f++) {
    if (keep[f]) {
      out.set(a.subarray(f * hop, (f + 1) * hop), o);
      o += hop;
    }
  }
  return out;
}

/** Seconds of speech in a 16 kHz signal according to speechOnly. */
export function speechSeconds(a: Float32Array): number {
  return speechOnly(a).length / 16_000;
}
