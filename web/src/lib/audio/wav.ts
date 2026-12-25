// WAV parsing and encoding. Parsing supports PCM 8/16/24/32-bit, IEEE float 32/64-bit and WAVE_FORMAT_EXTENSIBLE,
// and downmixes to mono float32 (average of channels).

export interface ParsedWav {
  sampleRate: number;
  channels: number;
  bitsPerSample: number;
  /** 1 = PCM integer, 3 = IEEE float */
  format: 1 | 3;
  frames: number;
  duration: number;
  /** Mono float32 in [-1, 1] */
  data: Float32Array;
}

function ascii(view: DataView, off: number, len: number): string {
  let s = '';
  for (let i = 0; i < len; i++) s += String.fromCharCode(view.getUint8(off + i));
  return s;
}

export function isWav(buf: ArrayBuffer | Uint8Array): boolean {
  const u = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  if (u.length < 12) return false;
  const tag = String.fromCharCode(u[0], u[1], u[2], u[3]);
  const wave = String.fromCharCode(u[8], u[9], u[10], u[11]);
  return (tag === 'RIFF' || tag === 'RF64') && wave === 'WAVE';
}

export function parseWav(input: ArrayBuffer | Uint8Array): ParsedWav {
  const u8 = input instanceof Uint8Array ? input : new Uint8Array(input);
  const view = new DataView(u8.buffer, u8.byteOffset, u8.byteLength);
  if (!isWav(u8)) throw new Error('Not a RIFF/WAVE file');
  const rf64 = ascii(view, 0, 4) === 'RF64';

  let off = 12;
  let format = 0;
  let channels = 0;
  let sampleRate = 0;
  let bitsPerSample = 0;
  let dataOff = -1;
  let dataLen = 0;
  let ds64DataLen = -1;

  while (off + 8 <= view.byteLength) {
    const id = ascii(view, off, 4);
    let size = view.getUint32(off + 4, true);
    const body = off + 8;
    if (id === 'ds64' && size >= 16) {
      const low = view.getUint32(body + 8, true);
      const high = view.getUint32(body + 12, true);
      ds64DataLen = low + high * 2 ** 32;
    } else if (id === 'fmt ') {
      if (size < 16) throw new Error('Invalid WAV fmt chunk');
      format = view.getUint16(body, true);
      channels = view.getUint16(body + 2, true);
      sampleRate = view.getUint32(body + 4, true);
      bitsPerSample = view.getUint16(body + 14, true);
      if (format === 0xfffe && size >= 40) {
        format = view.getUint16(body + 24, true); // first 2 bytes of the SubFormat GUID
      }
    } else if (id === 'data') {
      dataOff = body;
      if (rf64 && ds64DataLen >= 0) size = ds64DataLen;
      dataLen = Math.min(size, view.byteLength - body);
      break;
    }
    off = body + size + (size & 1);
  }

  if (dataOff < 0 || !format || !channels || !sampleRate) throw new Error('WAV file is missing fmt/data chunks');
  if (format !== 1 && format !== 3) throw new Error(`Unsupported WAV encoding (format tag ${format}); use the FFmpeg fallback`);
  if (bitsPerSample % 8 !== 0 || bitsPerSample < 8 || bitsPerSample > 64) throw new Error(`Unsupported WAV bit depth ${bitsPerSample}`);

  const bytesPerSample = bitsPerSample / 8;
  const frameBytes = bytesPerSample * channels;
  const frames = Math.floor(dataLen / frameBytes);
  const out = new Float32Array(frames);
  const inv = 1 / channels;

  for (let i = 0; i < frames; i++) {
    let sum = 0;
    const base = dataOff + i * frameBytes;
    for (let c = 0; c < channels; c++) {
      const o = base + c * bytesPerSample;
      let v: number;
      if (format === 3) {
        v = bitsPerSample === 64 ? view.getFloat64(o, true) : view.getFloat32(o, true);
      } else if (bitsPerSample === 8) {
        v = (view.getUint8(o) - 128) / 128;
      } else if (bitsPerSample === 16) {
        v = view.getInt16(o, true) / 32768;
      } else if (bitsPerSample === 24) {
        const b0 = view.getUint8(o);
        const b1 = view.getUint8(o + 1);
        const b2 = view.getUint8(o + 2);
        let x = b0 | (b1 << 8) | (b2 << 16);
        if (x & 0x800000) x |= ~0xffffff;
        v = x / 8388608;
      } else if (bitsPerSample === 32) {
        v = view.getInt32(o, true) / 2147483648;
      } else {
        // 40/48/56-bit integers are not produced in practice; read the high bits of the last 4 bytes? Reject instead.
        throw new Error(`Unsupported integer WAV bit depth ${bitsPerSample}`);
      }
      sum += v;
    }
    out[i] = sum * inv;
  }
  return { sampleRate, channels, bitsPerSample, format: format as 1 | 3, frames, duration: frames / sampleRate, data: out };
}

/** Encode mono float32 chunks as a 16-bit PCM WAV (RIFF), for downloads and OPFS playback. */
export function encodeWavPcm16(chunks: Float32Array[], sampleRate = 16_000, mimeType = 'audio/wav'): Blob {
  const n = chunks.reduce((a, c) => a + c.length, 0);
  const buf = new ArrayBuffer(44 + 2 * n);
  const b = new DataView(buf);
  const put = (o: number, t: string) => {
    for (let i = 0; i < t.length; i++) b.setUint8(o + i, t.charCodeAt(i));
  };
  put(0, 'RIFF');
  b.setUint32(4, 36 + 2 * n, true);
  put(8, 'WAVEfmt ');
  b.setUint32(16, 16, true);
  b.setUint16(20, 1, true);
  b.setUint16(22, 1, true);
  b.setUint32(24, sampleRate, true);
  b.setUint32(28, sampleRate * 2, true);
  b.setUint16(32, 2, true);
  b.setUint16(34, 16, true);
  put(36, 'data');
  b.setUint32(40, 2 * n, true);
  let o = 44;
  for (const c of chunks) {
    for (let i = 0; i < c.length; i++) {
      const v = Math.max(-1, Math.min(1, c[i]));
      b.setInt16(o, v < 0 ? v * 32768 : v * 32767, true);
      o += 2;
    }
  }
  return new Blob([buf], { type: mimeType });
}
