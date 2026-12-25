// Unit tests: timestamp formatting/parsing, clock display, file names, byte formatting and the debounce helper.

import { describe, expect, it, vi } from 'vitest';
import { debounce, formatBytes, formatClock, formatRelativeTime, formatTimestamp, parseTimestamp, sanitizeFileName } from '../../src/lib/util';

describe('formatTimestamp', () => {
  it('formats SRT (comma) and WebVTT (dot) timestamps', () => {
    expect(formatTimestamp(0, ',')).toBe('00:00:00,000');
    expect(formatTimestamp(1.25, ',')).toBe('00:00:01,250');
    expect(formatTimestamp(1.25, '.')).toBe('00:00:01.250');
    expect(formatTimestamp(61.005, '.')).toBe('00:01:01.005');
    expect(formatTimestamp(3661.999, ',')).toBe('01:01:01,999');
  });

  it('rounds to milliseconds and never emits negative times', () => {
    expect(formatTimestamp(1.2345, '.')).toBe('00:00:01.235'); // rounds half up to 2345 → 235? 1.2345*1000 = 1234.5 → 1235
    expect(formatTimestamp(-5, ',')).toBe('00:00:00,000');
    expect(formatTimestamp(59.9996, '.')).toBe('00:01:00.000');
  });

  it('stays stable over long-form durations (hours)', () => {
    expect(formatTimestamp(10 * 3600 + 2 * 60 + 3.042, '.')).toBe('10:02:03.042');
  });
});

describe('parseTimestamp', () => {
  it('parses hh:mm:ss.mmm, mm:ss.mmm and ss.mmm (comma or dot)', () => {
    expect(parseTimestamp('00:00:01,250')).toBe(1.25);
    expect(parseTimestamp('01:02.5')).toBe(62.5);
    expect(parseTimestamp('2.25')).toBe(2.25);
    expect(parseTimestamp(' 1:00:00 ')).toBe(3600);
    expect(parseTimestamp('00:00:01.2')).toBeCloseTo(1.2, 6);
    expect(parseTimestamp('00:00:01.25')).toBeCloseTo(1.25, 6);
  });

  it('round-trips with formatTimestamp', () => {
    for (const t of [0, 0.001, 3.5, 59.999, 61.2, 3599.123, 7200.008]) {
      expect(parseTimestamp(formatTimestamp(t, '.'))).toBeCloseTo(t, 6);
      expect(parseTimestamp(formatTimestamp(t, ','))).toBeCloseTo(t, 6);
    }
  });

  it('returns null for invalid input', () => {
    for (const bad of ['', 'abc', '1:2:3:4', '1:60', '1:00:75', '--:--', '1.2.3']) {
      expect(parseTimestamp(bad), bad).toBeNull();
    }
  });
});

describe('formatClock', () => {
  it('shows m:ss by default and h:mm:ss when hours are requested or needed', () => {
    expect(formatClock(0)).toBe('0:00');
    expect(formatClock(65.9)).toBe('1:05');
    expect(formatClock(65.9, { hours: true })).toBe('0:01:05');
    expect(formatClock(3661)).toBe('1:01:01');
    expect(formatClock(9.87, { tenths: true })).toBe('0:09.8');
    expect(formatClock(Number.NaN)).toBe('–');
  });
});

describe('file names and sizes', () => {
  it('sanitizes file names for exports', () => {
    expect(sanitizeFileName('interview / part:1 "final"?.srt')).toBe('interview _ part_1 _final__.srt');
    expect(sanitizeFileName('   ')).toBe('transcript');
    expect(sanitizeFileName('گفتار صبح')).toBe('گفتار صبح');
    expect(sanitizeFileName('a'.repeat(300)).length).toBe(120);
  });

  it('formats byte counts', () => {
    expect(formatBytes(0)).toBe('0 B');
    expect(formatBytes(512)).toBe('512 B');
    expect(formatBytes(1536)).toBe('1.5 KB');
    expect(formatBytes(1024 * 1024 * 1024 * 3)).toBe('3.0 GB');
  });

  it('formats relative time', () => {
    const now = 1_000_000_000;
    expect(formatRelativeTime(now - 10_000, now)).toBe('just now');
    expect(formatRelativeTime(now - 5 * 60_000, now)).toBe('5 min ago');
    expect(formatRelativeTime(now - 3 * 3600_000, now)).toBe('3 h ago');
    expect(formatRelativeTime(now - 2 * 86400_000, now)).toBe('2 d ago');
  });
});

describe('debounce', () => {
  it('coalesces calls, flushes pending work and can be cancelled', () => {
    vi.useFakeTimers();
    try {
      const fn = vi.fn();
      const d = debounce(fn, 100);
      d('a');
      d('b');
      vi.advanceTimersByTime(50);
      expect(fn).not.toHaveBeenCalled();
      vi.advanceTimersByTime(60);
      expect(fn).toHaveBeenCalledTimes(1);
      expect(fn).toHaveBeenLastCalledWith('b');
      d('c');
      d.flush();
      expect(fn).toHaveBeenCalledTimes(2);
      expect(fn).toHaveBeenLastCalledWith('c');
      d('d');
      d.cancel();
      vi.advanceTimersByTime(500);
      expect(fn).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
    }
  });
});
