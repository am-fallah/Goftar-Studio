// Unit tests: resampling (matches the upstream worklet algorithm), WAV parsing/encoding, PCM chunking,
// concatenation and the energy-based speech trimmer used before language identification.

import { describe, expect, it } from 'vitest';
import { StreamResampler, TARGET_RATE, dbfs, peak, resampleLinear, resampleTo16k } from '../../src/lib/audio/resample';
import { encodeWavPcm16, isWav, parseWav } from '../../src/lib/audio/wav';
import { chunkPcm, concatPcm } from '../../src/lib/audio/decode';
import { FILE_CHUNK_SAMPLES } from '../../src/lib/engine/protocol';
import { SPEECH_FRAME, speechOnly, speechSeconds } from '../../src/lib/audio/vad';

function sine(n: number, freq: number, rate: number, amp = 0.5): Float32Array {
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) out[i] = amp * Math.sin((2 * Math.PI * freq * i) / rate);
  return out;
}

describe('StreamResampler (upstream worklet algorithm)', () => {
  it('returns a copy unchanged at 16 kHz', () => {
    const input = new Float32Array([0.1, -0.2, 0.3]);
    const out = resampleTo16k(input, TARGET_RATE);
    expect(Array.from(out)).toEqual(Array.from(input));
    expect(out).not.toBe(input);
  });

  it('downsamples 48 kHz to 16 kHz at one third of the length', () => {
    const input = sine(48_000, 440, 48_000); // 1 s
    const out = resampleTo16k(input, 48_000);
    expect(Math.abs(out.length - 16_000)).toBeLessThanOrEqual(2);
    // The tone survives downsampling: peak amplitude is close to the input amplitude.
    expect(peak(out)).toBeGreaterThan(0.3);
    expect(peak(out)).toBeLessThanOrEqual(0.5 + 1e-6);
  });

  it('downsamples 44.1 kHz to 16 kHz (ratio 2.75625 ≥ 2, uses the 3-tap average)', () => {
    const input = sine(44_100, 300, 44_100); // 1 s
    const out = resampleTo16k(input, 44_100);
    expect(Math.abs(out.length - 16_000)).toBeLessThanOrEqual(3);
    expect(peak(out)).toBeGreaterThan(0.2);
  });

  it('upsamples 8 kHz to 16 kHz with plain linear interpolation', () => {
    const input = new Float32Array([0, 1, 0, -1, 0, 1]); // 8 kHz
    const out = resampleTo16k(input, 8_000);
    // Linear interpolation: [0, 0.5, 1, 0.5, 0, -0.5, -1, -0.5, 0, 0.5]
    expect(Array.from(out).map((v) => Math.round(v * 100) / 100)).toEqual([0, 0.5, 1, 0.5, 0, -0.5, -1, -0.5, 0, 0.5]);
  });

  it('produces the same number of samples regardless of block size, with only edge-level differences (matches the upstream worklet)', () => {
    // The upstream worklet mirrors the block edges of the 3-tap filter (`d = input[j+1] ?? input[j]`), so the output
    // value at a block edge depends slightly on the block size — but the time accumulator keeps the count identical.
    const input = sine(44_100, 700, 44_100, 0.8);
    const whole = resampleTo16k(input, 44_100);
    const at4096: Float32Array[] = [];
    {
      const rs = new StreamResampler(44_100);
      for (let off = 0; off < input.length; off += 4096) at4096.push(rs.push(input.subarray(off, Math.min(input.length, off + 4096))));
      at4096.push(rs.flush());
    }
    expect(Array.from(concatPcm(at4096))).toEqual(Array.from(whole)); // batch helper uses exactly this block size
    for (const block of [1, 7, 128, 99_999]) {
      const rs = new StreamResampler(44_100);
      const parts: Float32Array[] = [];
      for (let off = 0; off < input.length; off += block) parts.push(rs.push(input.subarray(off, Math.min(input.length, off + block))));
      parts.push(rs.flush());
      const got = concatPcm(parts);
      expect(got.length, `block ${block}`).toBe(whole.length);
      let maxDiff = 0;
      for (let i = 0; i < got.length; i++) maxDiff = Math.max(maxDiff, Math.abs(got[i] - whole[i]));
      expect(maxDiff, `block ${block}`).toBeLessThan(0.05);
    }
  });

  it('applies the 3-tap average (a+b+d)/3 when the ratio is 2 or more, plain linear otherwise', () => {
    // ratio 3 (48 kHz): filtered x = [0, 0, 1/3, 2/3, 1, 1, 1]; emitted at t = 0, 3 → x[0], x[3]
    const out3 = new StreamResampler(48_000).push(new Float32Array([0, 0, 0, 1, 1, 1, 1]));
    expect(Array.from(out3).map((v) => Math.round(v * 1e5) / 1e5)).toEqual([0, 0.66667]);
    // ratio 2 (32 kHz): x = [1/3, 2/3, 1, 1]; emitted at t = 0, 2 → x[0], x[2]
    const out2 = new StreamResampler(32_000).push(new Float32Array([0, 1, 1, 1]));
    expect(Array.from(out2).map((v) => Math.round(v * 1e5) / 1e5)).toEqual([0.33333, 1]);
    // ratio 1.5 (24 kHz, plain linear): emitted at t = 0, 1.5, 3, 4.5 → 0, 0.5, -1, 0.5
    const out15 = new StreamResampler(24_000).push(new Float32Array([0, 1, 0, -1, 0, 1]));
    expect(Array.from(out15).map((v) => Math.round(v * 1e5) / 1e5)).toEqual([0, 0.5, -1, 0.5]);
  });

  it('rejects non-positive sample rates', () => {
    expect(() => new StreamResampler(0)).toThrow();
    expect(() => resampleTo16k(new Float32Array(4), 0)).toThrow();
  });

  it('flush() never emits a trailing partial sample (keeps live and file paths aligned)', () => {
    const rs = new StreamResampler(48_000);
    const out = rs.push(new Float32Array([1, 2, 3, 4])); // ratio 3: t=0 emits x[0], then t=3 is not < n-1=3
    expect(out.length).toBe(1);
    expect(rs.flush().length).toBe(0);
    // the accumulator carries across pushes: the next block continues at t = 3 - 4 = -1 → emits at local t = -1? no:
    // t = -1 → k = -1 → the guard emits the previous block's last filtered sample (11/3); then t = 2 → x[2] = 7.
    const more = rs.push(new Float32Array([5, 6, 7, 8]));
    expect(more.length).toBe(2);
    expect(more[0]).toBeCloseTo(11 / 3, 5); // edge sample from the previous block
    expect(more[1]).toBeCloseTo(7, 5);
  });
});

describe('resampleLinear / levels', () => {
  it('resamples to an arbitrary rate by linear interpolation', () => {
    const out = resampleLinear(new Float32Array([0, 1, 0, -1]), 4, 8);
    // 8 output samples for 4 input frames at ratio 0.5; the last one clamps to the final input sample.
    expect(Array.from(out)).toEqual([0, 0.5, 1, 0.5, 0, -0.5, -1, -1]);
    expect(out.length).toBe(8);
  });
  it('dbfs and peak report signal level', () => {
    const half = new Float32Array(1000).fill(0.5);
    expect(dbfs(half)).toBeCloseTo(20 * Math.log10(0.5), 1);
    expect(peak(half)).toBe(0.5);
    expect(dbfs(new Float32Array(1000))).toBeLessThan(-100);
  });
});

describe('WAV encoding and parsing', () => {
  it('round-trips mono float chunks through 16-bit PCM', async () => {
    const a = new Float32Array([0, 0.5, -0.5, 0.25, -0.25, 1, -1]);
    const b = new Float32Array([0.125, -0.125]);
    const blob = encodeWavPcm16([a, b], 16_000);
    expect(blob.type).toBe('audio/wav');
    expect(blob.size).toBe(44 + 2 * (a.length + b.length));
    const parsed = parseWav(await blob.arrayBuffer());
    expect(parsed.sampleRate).toBe(16_000);
    expect(parsed.channels).toBe(1);
    expect(parsed.bitsPerSample).toBe(16);
    expect(parsed.format).toBe(1);
    expect(parsed.frames).toBe(9);
    expect(parsed.duration).toBeCloseTo(9 / 16_000, 9);
    for (let i = 0; i < a.length; i++) expect(parsed.data[i]).toBeCloseTo(a[i], 3);
    expect(parsed.data[7]).toBeCloseTo(0.125, 3);
    expect(parsed.data[8]).toBeCloseTo(-0.125, 3);
  });

  it('clamps out-of-range samples when encoding', async () => {
    const blob = encodeWavPcm16([new Float32Array([2, -2])], 8_000);
    const parsed = parseWav(await blob.arrayBuffer());
    expect(parsed.data[0]).toBeCloseTo(32767 / 32768, 4);
    expect(parsed.data[1]).toBe(-1);
  });

  function wav(opts: { rate: number; channels: number; bits: number; format?: number; data: ArrayBuffer }): Uint8Array {
    const { rate, channels, bits, data } = opts;
    const format = opts.format ?? 1;
    const buf = new ArrayBuffer(44 + data.byteLength);
    const v = new DataView(buf);
    const put = (o: number, s: string) => {
      for (let i = 0; i < s.length; i++) v.setUint8(o + i, s.charCodeAt(i));
    };
    put(0, 'RIFF');
    v.setUint32(4, 36 + data.byteLength, true);
    put(8, 'WAVE');
    put(12, 'fmt ');
    v.setUint32(16, 16, true);
    v.setUint16(20, format, true);
    v.setUint16(22, channels, true);
    v.setUint32(24, rate, true);
    v.setUint32(28, (rate * channels * bits) / 8, true);
    v.setUint16(32, (channels * bits) / 8, true);
    v.setUint16(34, bits, true);
    put(36, 'data');
    v.setUint32(40, data.byteLength, true);
    new Uint8Array(buf, 44).set(new Uint8Array(data));
    return new Uint8Array(buf);
  }

  it('downmixes stereo 16-bit PCM to mono (average of channels)', () => {
    const data = new ArrayBuffer(8); // 2 frames, L/R
    const dv = new DataView(data);
    dv.setInt16(0, 16384, true);
    dv.setInt16(2, -16384, true); // average 0
    dv.setInt16(4, 32767, true);
    dv.setInt16(6, 32767, true); // average ≈ 1
    const parsed = parseWav(wav({ rate: 44_100, channels: 2, bits: 16, data }));
    expect(parsed.channels).toBe(2);
    expect(parsed.frames).toBe(2);
    expect(parsed.data[0]).toBeCloseTo(0, 5);
    expect(parsed.data[1]).toBeCloseTo(32767 / 32768, 4);
  });

  it('parses 8-bit, 24-bit, 32-bit PCM and 32-bit float WAV', () => {
    const u8 = new ArrayBuffer(3);
    new Uint8Array(u8).set([128, 255, 0]); // 0, ≈+0.992, -1
    const p8 = parseWav(wav({ rate: 16_000, channels: 1, bits: 8, data: u8 }));
    expect(p8.data[0]).toBe(0);
    expect(p8.data[1]).toBeCloseTo(127 / 128, 5);
    expect(p8.data[2]).toBe(-1);

    const i24 = new ArrayBuffer(6);
    const d24 = new DataView(i24);
    d24.setUint8(0, 0x00);
    d24.setUint8(1, 0x00);
    d24.setUint8(2, 0x40); // 0x400000 = 4194304 = +0.5
    d24.setUint8(3, 0x00);
    d24.setUint8(4, 0x00);
    d24.setUint8(5, 0xc0); // -0.5
    const p24 = parseWav(wav({ rate: 16_000, channels: 1, bits: 24, data: i24 }));
    expect(p24.data[0]).toBeCloseTo(0.5, 6);
    expect(p24.data[1]).toBeCloseTo(-0.5, 6);

    const i32 = new ArrayBuffer(8);
    const d32 = new DataView(i32);
    d32.setInt32(0, 0x40000000, true); // +0.5
    d32.setInt32(4, -0x40000000, true); // -0.5
    const p32 = parseWav(wav({ rate: 16_000, channels: 1, bits: 32, data: i32 }));
    expect(p32.data[0]).toBeCloseTo(0.5, 6);
    expect(p32.data[1]).toBeCloseTo(-0.5, 6);

    const f32 = new ArrayBuffer(8);
    const df = new DataView(f32);
    df.setFloat32(0, 0.25, true);
    df.setFloat32(4, -0.75, true);
    const pf = parseWav(wav({ rate: 16_000, channels: 1, bits: 32, format: 3, data: f32 }));
    expect(pf.format).toBe(3);
    expect(pf.data[0]).toBeCloseTo(0.25, 6);
    expect(pf.data[1]).toBeCloseTo(-0.75, 6);
  });

  it('rejects non-WAV data and unsupported encodings with a readable error', () => {
    expect(isWav(new Uint8Array([1, 2, 3, 4]))).toBe(false);
    expect(() => parseWav(new Uint8Array(100))).toThrow(/RIFF/);
    const bad = wav({ rate: 16_000, channels: 1, bits: 16, format: 0x55, data: new ArrayBuffer(4) }); // MP3 inside WAV
    expect(() => parseWav(bad)).toThrow(/Unsupported WAV encoding/);
  });
});

describe('PCM chunking (bounded memory, cancellable)', () => {
  it('yields exact-size chunks and a short tail regardless of source block boundaries', async () => {
    const source = [new Float32Array([1, 2, 3]), new Float32Array([4, 5]), new Float32Array([6, 7, 8, 9, 10])];
    const out: number[][] = [];
    for await (const c of chunkPcm(source, 4)) out.push(Array.from(c));
    expect(out).toEqual([[1, 2, 3, 4], [5, 6, 7, 8], [9, 10]]);
    // without release the source is untouched
    expect(Array.from(source[0])).toEqual([1, 2, 3]);
  });

  it('produces a single chunk for audio shorter than one chunk and nothing for empty input', async () => {
    const one = concatPcm(await collect(chunkPcm([new Float32Array(10).fill(1)], 80_000)));
    expect(one.length).toBe(10);
    const empty: Float32Array[] = [];
    for await (const c of chunkPcm([new Float32Array(0), new Float32Array(0)], 80_000)) empty.push(c);
    expect(empty).toEqual([]);
  });

  it('releases consumed source blocks when release=true', async () => {
    const source = [new Float32Array(6).fill(1), new Float32Array(6).fill(2)];
    for await (const _c of chunkPcm(source, 4, { release: true })) void _c;
    expect(source.every((s) => s.length === 0)).toBe(true);
  });

  it('uses 5-second chunks (80 000 samples at 16 kHz) for the worker file API', () => {
    expect(FILE_CHUNK_SAMPLES).toBe(80_000);
    expect(FILE_CHUNK_SAMPLES / 16_000).toBe(5);
  });

  it('stops within one chunk when the signal is aborted', async () => {
    const abort = new AbortController();
    const source = Array.from({ length: 10 }, () => new Float32Array(FILE_CHUNK_SAMPLES).fill(1));
    let seen = 0;
    await expect(
      (async () => {
        for await (const c of chunkPcm(source, FILE_CHUNK_SAMPLES, { signal: abort.signal })) {
          seen++;
          expect(c.length).toBe(FILE_CHUNK_SAMPLES);
          if (seen === 2) abort.abort();
        }
      })(),
    ).rejects.toMatchObject({ name: 'AbortError' });
    expect(seen).toBe(2);
  });

  it('reassembles chunks losslessly with concatPcm and honours maxSamples', async () => {
    const original = Float32Array.from({ length: 1000 }, (_, i) => i / 1000);
    const chunks = await collect(chunkPcm([original.subarray(0, 333), original.subarray(333)], 128));
    expect(chunks.map((c) => c.length)).toEqual([128, 128, 128, 128, 128, 128, 128, 104]);
    expect(Array.from(concatPcm(chunks))).toEqual(Array.from(original));
    expect(Array.from(concatPcm(chunks, 300))).toEqual(Array.from(original.subarray(0, 300)));
  });
});

describe('speechOnly (energy-based trimming before tinylid)', () => {
  it('keeps a loud burst with 200 ms padding and drops silent frames', () => {
    const n = 16_000 * 2; // 2 s = 66 frames of 30 ms (last partial frame ignored)
    const a = new Float32Array(n);
    for (let i = 0; i < n; i++) a[i] = 1e-4 * Math.sin(i * 0.3); // about -83 dBFS
    for (let f = 30; f < 34; f++) {
      for (let i = f * SPEECH_FRAME; i < (f + 1) * SPEECH_FRAME; i++) a[i] = 0.4 * Math.sin(i * 0.1);
    }
    const out = speechOnly(a);
    const frames = out.length / SPEECH_FRAME;
    // burst frames 30..33 plus 7 frames (200 ms) of padding on each side → 18 frames = 540 ms
    expect(frames).toBe(18);
    expect(out.length).toBe(18 * SPEECH_FRAME);
    expect(speechSeconds(a)).toBeCloseTo((18 * SPEECH_FRAME) / 16_000, 6);
    // the trimmed signal only contains the burst and its padding, not the quiet start/end
    expect(peak(out)).toBeGreaterThan(0.35);
  });

  it('returns an empty array for silence-only or sub-frame input', () => {
    expect(speechOnly(new Float32Array(16_000)).length).toBe(0); // constant floor → nothing above floor+12
    expect(speechOnly(new Float32Array(100)).length).toBe(0);
  });
});

async function collect<T>(gen: AsyncGenerator<T>): Promise<T[]> {
  const out: T[] = [];
  for await (const x of gen) out.push(x);
  return out;
}
