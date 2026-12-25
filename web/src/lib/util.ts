// Small shared helpers (pure functions, no DOM assumptions except where noted).

export function uid(prefix = ''): string {
  const rand =
    typeof crypto !== 'undefined' && 'randomUUID' in crypto
      ? crypto.randomUUID().replace(/-/g, '').slice(0, 16)
      : Math.random().toString(36).slice(2, 12) + Date.now().toString(36);
  return prefix ? `${prefix}_${rand}` : rand;
}

export const clamp = (v: number, lo: number, hi: number): number => Math.min(hi, Math.max(lo, v));

export const sleep = (ms: number): Promise<void> => new Promise((r) => setTimeout(r, ms));

export function cn(...parts: Array<string | false | null | undefined>): string {
  return parts.filter(Boolean).join(' ');
}

export function formatBytes(bytes: number, digits = 1): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  const i = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)));
  const v = bytes / Math.pow(1024, i);
  return `${v.toFixed(i === 0 ? 0 : v >= 100 ? 0 : digits)} ${units[i]}`;
}

/** m:ss or h:mm:ss. */
export function formatClock(seconds: number, opts: { hours?: boolean; tenths?: boolean } = {}): string {
  if (!Number.isFinite(seconds)) return '–';
  const neg = seconds < 0;
  let s = Math.abs(seconds);
  const h = Math.floor(s / 3600);
  s -= h * 3600;
  const m = Math.floor(s / 60);
  s -= m * 60;
  const whole = Math.floor(s);
  const frac = opts.tenths ? `.${Math.floor((s - whole) * 10)}` : '';
  const body =
    opts.hours || h > 0
      ? `${h}:${String(m).padStart(2, '0')}:${String(whole).padStart(2, '0')}${frac}`
      : `${m}:${String(whole).padStart(2, '0')}${frac}`;
  return (neg ? '-' : '') + body;
}

/** SRT/VTT style timestamp: 00:00:01,250 or 00:00:01.250 */
export function formatTimestamp(seconds: number, sep: ',' | '.' = ','): string {
  const ms = Math.max(0, Math.round(seconds * 1000));
  const h = Math.floor(ms / 3600000);
  const m = Math.floor((ms % 3600000) / 60000);
  const s = Math.floor((ms % 60000) / 1000);
  const r = ms % 1000;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}${sep}${String(r).padStart(3, '0')}`;
}

/**
 * Parse a timestamp written as `hh:mm:ss[.,mmm]`, `mm:ss[.,mmm]` or `ss[.mmm]`. Returns seconds, or null when the
 * input cannot be parsed. Used by the subtitle cue time fields.
 */
export function parseTimestamp(input: string): number | null {
  const s = input.trim().replace(',', '.');
  if (!s) return null;
  const m = /^(?:(\d+):)?(?:(\d{1,2}):)?(\d{1,2})(?:\.(\d{1,3}))?$/.exec(s);
  if (!m) return null;
  const parts = s.split(':');
  if (parts.length > 3) return null;
  let h = 0;
  let min = 0;
  let sec: number;
  let frac = 0;
  if (parts.length === 3) {
    h = Number(parts[0]);
    min = Number(parts[1]);
    const [secStr, fracStr] = parts[2].split('.');
    sec = Number(secStr);
    frac = fracStr ? Number(fracStr.padEnd(3, '0').slice(0, 3)) / 1000 : 0;
  } else if (parts.length === 2) {
    min = Number(parts[0]);
    const [secStr, fracStr] = parts[1].split('.');
    sec = Number(secStr);
    frac = fracStr ? Number(fracStr.padEnd(3, '0').slice(0, 3)) / 1000 : 0;
  } else {
    const [secStr, fracStr] = parts[0].split('.');
    sec = Number(secStr);
    frac = fracStr ? Number(fracStr.padEnd(3, '0').slice(0, 3)) / 1000 : 0;
  }
  if (![h, min, sec, frac].every(Number.isFinite)) return null;
  if (min > 59 || sec > 59) return null;
  return h * 3600 + min * 60 + sec + frac;
}

export function formatRelativeTime(ts: number, now = Date.now()): string {
  const diff = Math.max(0, now - ts);
  const min = Math.floor(diff / 60000);
  if (min < 1) return 'just now';
  if (min < 60) return `${min} min ago`;
  const h = Math.floor(min / 60);
  if (h < 24) return `${h} h ago`;
  const d = Math.floor(h / 24);
  if (d < 30) return `${d} d ago`;
  try {
    return new Date(ts).toLocaleDateString();
  } catch {
    return new Date(ts).toISOString().slice(0, 10);
  }
}

export async function sha256Hex(data: ArrayBuffer | Uint8Array | Blob): Promise<string> {
  let buf: ArrayBuffer;
  if (data instanceof Blob) buf = await data.arrayBuffer();
  else if (data instanceof Uint8Array) {
    // Copy into a plain ArrayBuffer (slices of larger buffers must not be hashed wholesale).
    buf = data.byteOffset === 0 && data.byteLength === data.buffer.byteLength ? (data.buffer as ArrayBuffer) : data.slice().buffer;
  } else buf = data;
  const digest = await crypto.subtle.digest('SHA-256', buf);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

export function hexToBytes(hex: string): Uint8Array {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export function sanitizeFileName(name: string): string {
  return (
    name
      .replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 120) || 'transcript'
  );
}

/** Trigger a browser download for a Blob (browser only). */
export function downloadBlob(blob: Blob, fileName: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = fileName;
  a.rel = 'noopener';
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 30_000);
}

export function stableStringify(value: unknown): string {
  if (value === null || typeof value !== 'object') return JSON.stringify(value);
  if (Array.isArray(value)) return `[${value.map(stableStringify).join(',')}]`;
  const obj = value as Record<string, unknown>;
  return `{${Object.keys(obj)
    .sort()
    .filter((k) => obj[k] !== undefined)
    .map((k) => `${JSON.stringify(k)}:${stableStringify(obj[k])}`)
    .join(',')}}`;
}

export function deepClone<T>(v: T): T {
  return typeof structuredClone === 'function' ? structuredClone(v) : (JSON.parse(JSON.stringify(v)) as T);
}

/** Debounce helper that also exposes flush/cancel. */
export function debounce<A extends unknown[]>(fn: (...args: A) => void, ms: number): ((...args: A) => void) & { flush: () => void; cancel: () => void } {
  let timer: ReturnType<typeof setTimeout> | null = null;
  let lastArgs: A | null = null;
  const run = () => {
    timer = null;
    if (lastArgs) {
      const a = lastArgs;
      lastArgs = null;
      fn(...a);
    }
  };
  const wrapped = (...args: A) => {
    lastArgs = args;
    if (timer) clearTimeout(timer);
    timer = setTimeout(run, ms);
  };
  wrapped.flush = () => {
    if (timer) clearTimeout(timer);
    run();
  };
  wrapped.cancel = () => {
    if (timer) clearTimeout(timer);
    timer = null;
    lastArgs = null;
  };
  return wrapped;
}

/** localStorage JSON helpers that never throw. */
export function readJson<T>(key: string, fallback: T): T {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return fallback;
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

export function writeJson(key: string, value: unknown): void {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {
    /* quota or privacy mode */
  }
}
