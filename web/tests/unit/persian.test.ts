// Unit tests: non-destructive Persian normalization, RTL direction detection, digits and the EN/FA UI dictionary.

import { describe, expect, it } from 'vitest';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import {
  ZWNJ,
  applyTextStyle,
  containsPersian,
  detectScriptLanguage,
  detectTextDirection,
  normalizePersianText,
  toPersianDigits,
} from '../../src/lib/text/persian';
import { localizeNumber, persianDictionary, translate } from '../../src/lib/i18n';

describe('normalizePersianText (display-only, non-destructive)', () => {
  it('maps Arabic Yeh/Alef Maksura to Persian Yeh and Arabic Kaf to Persian Keheh', () => {
    expect(normalizePersianText('كتاب عربي')).toBe('کتاب عربی');
    expect(normalizePersianText('موسى')).toBe('موسی');
    expect(normalizePersianText('كيك')).toBe('کیک');
  });

  it('removes kashida but preserves ZWNJ (half-space), spaces, digits and punctuation', () => {
    const withKashida = 'ســـلام';
    expect(normalizePersianText(withKashida)).toBe('سلام');
    const half = `می${ZWNJ}روم`;
    expect(normalizePersianText(half)).toBe(half);
    expect(normalizePersianText(half).includes('\u200c')).toBe(true);
    expect(normalizePersianText('۱۲۳، 456! «سلام»')).toBe('۱۲۳، 456! «سلام»');
  });

  it('leaves already-Persian text and Latin text untouched', () => {
    const fa = 'این یک آزمونِ ساده است.';
    expect(normalizePersianText(fa)).toBe(fa);
    expect(normalizePersianText('Hello, world! 123')).toBe('Hello, world! 123');
    expect(normalizePersianText('')).toBe('');
  });
});

describe('toPersianDigits', () => {
  it('converts ASCII and Arabic-Indic digits to Persian digits', () => {
    expect(toPersianDigits('0123456789')).toBe('۰۱۲۳۴۵۶۷۸۹');
    expect(toPersianDigits('٠١٢٣٤٥٦٧٨٩')).toBe('۰۱۲۳۴۵۶۷۸۹');
    expect(toPersianDigits('زمان: 12:05، 3 فایل')).toBe('زمان: ۱۲:۰۵، ۳ فایل');
    expect(toPersianDigits('')).toBe('');
  });

  it('applyTextStyle composes normalization then digits without touching the source string', () => {
    const src = 'كتاب 12';
    expect(applyTextStyle(src, {})).toBe(src);
    expect(applyTextStyle(src, { normalizePersian: true })).toBe('کتاب 12');
    expect(applyTextStyle(src, { persianDigits: true })).toBe('كتاب ۱۲');
    expect(applyTextStyle(src, { normalizePersian: true, persianDigits: true })).toBe('کتاب ۱۲');
    expect(src).toBe('كتاب 12');
  });
});

describe('RTL / script detection', () => {
  it('detects direction from the first strong character', () => {
    expect(detectTextDirection('سلام دنیا')).toBe('rtl');
    expect(detectTextDirection('Hello world')).toBe('ltr');
    expect(detectTextDirection('123 — «سلام»')).toBe('rtl');
    expect(detectTextDirection('12: Hello')).toBe('ltr');
    expect(detectTextDirection('...')).toBe('ltr');
    expect(detectTextDirection('')).toBe('ltr');
  });

  it('containsPersian recognizes Arabic-script letters only', () => {
    expect(containsPersian('سلام')).toBe(true);
    expect(containsPersian('مرحبا')).toBe(true);
    expect(containsPersian('Hello 123')).toBe(false);
    expect(containsPersian('')).toBe(false);
  });

  it('detectScriptLanguage distinguishes Persian from Arabic and Latin', () => {
    expect(detectScriptLanguage('این یک متن فارسی است که پژواک دارد')).toBe('fa');
    expect(detectScriptLanguage('مرحبا بكم في هذا الكتاب الجديد')).toBe('ar');
    expect(detectScriptLanguage('Hello world')).toBe('ltr');
  });
});

describe('UI localization dictionary (English source strings → Persian)', () => {
  const fa = persianDictionary();

  it('has non-empty Persian values and preserves {placeholder} names', () => {
    const entries = Object.entries(fa);
    expect(entries.length).toBeGreaterThan(600);
    for (const [key, value] of entries) {
      expect(value.trim().length, `empty translation for ${JSON.stringify(key)}`).toBeGreaterThan(0);
      const placeholders = [...key.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();
      const got = [...value.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();
      expect(got, `placeholder mismatch for ${JSON.stringify(key)}`).toEqual(placeholders);
      // no accidental newlines/tabs in UI labels
      expect(/[\n\t]/.test(value), `control whitespace in ${JSON.stringify(value)}`).toBe(false);
    }
  });

  it('translate() falls back to the English key for missing entries and substitutes variables', () => {
    expect(translate('en', 'Home')).toBe('Home');
    expect(translate('fa', 'Home')).toBe('خانه');
    expect(translate('fa', 'This key does not exist')).toBe('This key does not exist');
    expect(translate('fa', 'Track {n}', { n: 2 })).toBe('ترک 2');
    expect(translate('en', 'Track {n}', { n: 2 })).toBe('Track 2');
  });

  it('every literal t(...) key used in src/ has a Persian translation', () => {
    const root = join(__dirname, '..', '..', 'src');
    const walk = (d: string): string[] =>
      readdirSync(d).flatMap((f) => {
        const p = join(d, f);
        return statSync(p).isDirectory() ? walk(p) : [p];
      });
    const files = walk(root).filter((f) => /\.(tsx?|ts)$/.test(f) && !f.endsWith('i18n.ts'));
    const missing = new Set<string>();
    let checked = 0;
    for (const f of files) {
      const src = readFileSync(f, 'utf8');
      for (const m of src.matchAll(/(?<![\w.])t\(\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)")/g)) {
        const key = (m[1] ?? m[2]).replace(/\\'/g, "'");
        // t() is also used for tiny keys such as stage names; real UI labels are words/phrases.
        if (key.length < 2 || /^[a-z0-9_.-]+$/.test(key)) continue;
        checked++;
        if (!(key in fa)) missing.add(key);
      }
    }
    expect(checked).toBeGreaterThan(300);
    expect([...missing]).toEqual([]);
  });

  it('localizeNumber uses Persian digits only when requested for the Persian UI', () => {
    expect(localizeNumber(1234, 'fa', true)).toBe('۱۲۳۴');
    expect(localizeNumber(1234, 'fa', false)).toBe('1234');
    expect(localizeNumber(1234, 'en', true)).toBe('1234');
    expect(localizeNumber('12:05', 'fa', true)).toBe('۱۲:۰۵');
  });
});
