// Unit tests: generated model catalog invariants, language/model resolution and tinylid candidate lists.

import { describe, expect, it } from 'vitest';
import { readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import {
  ALL_LANGUAGES,
  ASR_MODELS,
  CORE_ASSETS,
  RUNTIME_FILES,
  TINYLID_CLASSES,
  UPSTREAM,
  allModelLanguageCodes,
  baseLang,
  isRtlLanguage,
  languageInfo,
  languageName,
  lidCandidates,
  lidKnowsLanguage,
  modelById,
  modelForLanguage,
  modelsForLanguage,
  normLang,
  preferredVariant,
  resolveLanguageForModel,
  tinylidClassList,
} from '../../src/lib/models/catalog';

describe('pinned upstream metadata', () => {
  it('matches the pinned TinyASR commit / model revision / API version', () => {
    expect(UPSTREAM.commit).toBe('39021c5372df3d311c9968583c60331e03ab097b');
    expect(UPSTREAM.hfRevision).toBe('7a22af6ecb5b28aab96afb92be6b528b079a4d7d');
    expect(UPSTREAM.apiVersion).toBe(10);
    expect(UPSTREAM.repo).toContain('dkaraush/tinyasr');
    expect(UPSTREAM.hfRepo).toBe('TelegramMessenger/TinyASR');
  });
});

describe('model catalog', () => {
  it('contains the 38 upstream TinyASR models with unique ids and file names', () => {
    expect(ASR_MODELS.length).toBe(38);
    expect(new Set(ASR_MODELS.map((m) => m.id)).size).toBe(38);
    expect(new Set(ASR_MODELS.map((m) => m.file)).size).toBe(38);
    expect(new Set(ASR_MODELS.map((m) => m.sha256)).size).toBe(38);
    for (const m of ASR_MODELS) {
      expect(m.sha256, m.id).toMatch(/^[0-9a-f]{64}$/);
      expect(m.rawBytes, m.id).toBeGreaterThan(1_000_000);
      expect(m.gzBytes, m.id).toBeLessThanOrEqual(m.rawBytes);
      expect(m.file, m.id).toBe(`${m.id}.tzf`);
      expect(m.gzFile, m.id).toBe(`${m.id}.tzf.gz`);
      expect(m.chunkMs, m.id).toBeGreaterThan(0);
      expect(m.langs.length, m.id).toBeGreaterThan(0);
      expect(m.nameEn.length, m.id).toBeGreaterThan(0);
      expect(m.nameNative.length, m.id).toBeGreaterThan(0);
    }
  });

  it('includes Persian (fa) and the bundled English/Russian/Ukrainian (en-ru-uk) packs', () => {
    const fa = modelById('fa');
    expect(fa).toBeDefined();
    expect(fa!.langs.some((l) => l.code === 'fa')).toBe(true);
    const enru = modelById('en-ru-uk');
    expect(enru).toBeDefined();
    const codes = enru!.langs.map((l) => l.code);
    expect(codes).toEqual(expect.arrayContaining(['en', 'ru', 'uk']));
    expect(modelById('does-not-exist')).toBeUndefined();
  });

  it('covers 90+ distinct language entries with unique normalized codes', () => {
    expect(ALL_LANGUAGES.length).toBeGreaterThanOrEqual(90);
    expect(new Set(ALL_LANGUAGES.map((l) => normLang(l.code))).size).toBe(ALL_LANGUAGES.length);
    expect(allModelLanguageCodes()).toEqual(ALL_LANGUAGES.map((l) => l.code));
    for (const l of ALL_LANGUAGES) {
      expect(l.en.length, l.code).toBeGreaterThan(0);
      expect(l.native.length, l.code).toBeGreaterThan(0);
    }
  });

  it('runtime wasm files and core assets are pinned by SHA-256 and present in public/', () => {
    const pub = join(__dirname, '..', '..', 'public');
    const runtimeNames = ['tinyasr.wasm', 'tinyasr-mt.wasm', 'tinyasr-relaxed.wasm', 'tinyasr-mt-relaxed.wasm'] as const;
    for (const name of runtimeNames) {
      const f = RUNTIME_FILES[name];
      expect(f, name).toBeDefined();
      expect(f.sha256, name).toMatch(/^[0-9a-f]{64}$/);
      expect(existsSync(join(pub, f.url)), f.url).toBe(true);
    }
    const coreIds = ['silero_vad.onnx', 'tinypar.tpar', 'tinylid.bin'] as const;
    for (const id of coreIds) {
      const a = CORE_ASSETS[id];
      expect(a, id).toBeDefined();
      expect(a.sha256, id).toMatch(/^[0-9a-f]{64}$/);
      expect(a.gzBytes, id).toBeGreaterThan(1000);
      expect(existsSync(join(pub, a.url)), a.url).toBe(true);
    }
    // bundled preview packs exist in public/models
    for (const id of ['fa', 'en-ru-uk']) {
      const m = modelById(id)!;
      expect(existsSync(join(pub, 'models', m.gzFile)), m.gzFile).toBe(true);
    }
  });

  it('catalog checksums match the upstream probe metadata (no hand edits)', () => {
    const probe = JSON.parse(readFileSync(join(__dirname, '..', '..', 'upstream', 'probe.json'), 'utf8')) as Record<string, unknown>;
    // probe.json shape: { models: {id: {sha256, ...}} } or similar – locate sha256 values generically
    const flat = new Map<string, string>();
    const visit = (v: unknown, key: string): void => {
      if (!v || typeof v !== 'object') return;
      const obj = v as Record<string, unknown>;
      if (typeof obj.sha256 === 'string') flat.set(key, obj.sha256);
      for (const [k, child] of Object.entries(obj)) {
        if (typeof child === 'object' && child) visit(child, /^[a-z0-9-]+$/i.test(k) ? k : key);
      }
    };
    visit(probe, '');
    if (flat.size) {
      for (const m of ASR_MODELS) {
        const recorded = flat.get(m.id) ?? flat.get(m.file) ?? flat.get(m.gzFile);
        if (recorded) expect(recorded, m.id).toBe(m.sha256);
      }
    }
  });
});

describe('language helpers', () => {
  it('normalizes and strips variant codes', () => {
    expect(normLang(' FA ')).toBe('fa');
    expect(normLang('uz_Cyrl')).toBe('uz-cyrl');
    expect(normLang(null)).toBe('');
    expect(normLang(undefined)).toBe('');
    expect(baseLang('uz-Cyrl')).toBe('uz');
  });

  it('looks up language info and names in English and Persian', () => {
    expect(languageInfo('fa')?.en).toBe('Persian');
    expect(languageName('fa', 'en')).toBe('Persian');
    expect(languageName('fa', 'fa')).toBe('فارسی');
    expect(languageName('en', 'fa')).toBe('انگلیسی');
    expect(languageName('xx-unknown', 'en')).toBe('xx-unknown');
    expect(isRtlLanguage('fa')).toBe(true);
    expect(isRtlLanguage('ar-EG')).toBe(true);
    expect(isRtlLanguage('en')).toBe(false);
    expect(isRtlLanguage(null)).toBe(false);
    expect(isRtlLanguage('he')).toBe(true);
  });

  it('chooses a model for a language, preferring an exact catalog match', () => {
    const fa = modelForLanguage('fa');
    expect(fa?.model.id).toBe('fa');
    expect(fa?.lang).toBe('fa');
    const en = modelForLanguage('en');
    expect(en?.model).toBeDefined();
    expect(en?.model.langs.some((l) => l.code === 'en')).toBe(true);
    expect(modelForLanguage('zz-unknown')).toBeNull();
    expect(modelsForLanguage('fa').some((m) => m.id === 'fa')).toBe(true);
    const enru = modelById('en-ru-uk')!;
    expect(resolveLanguageForModel(enru, 'ru')).toBe('ru');
    expect(resolveLanguageForModel(enru, 'fa')).toBeNull();
    expect(preferredVariant(enru, 'ru', {})).toBe('ru');
    expect(preferredVariant(enru, 'zz', {})).toBe(enru.langs[0].code);
  });

  it('builds deduplicated tinylid candidate lists from model languages', () => {
    const csv = lidCandidates(['fa', 'en-ru-uk']);
    const parts = csv.split(',');
    expect(parts).toEqual(expect.arrayContaining(['fa', 'en', 'ru', 'uk']));
    expect(new Set(parts.map(normLang)).size).toBe(parts.length);
    expect(lidCandidates(['unknown-model'])).toBe('');
    expect(lidCandidates(['fa', 'fa'])).toBe(lidCandidates(['fa']));
  });

  it('knows tinylid classes (79) and which languages tinylid can identify', () => {
    expect(TINYLID_CLASSES.length).toBe(79);
    expect(tinylidClassList()).toBe(TINYLID_CLASSES);
    expect(lidKnowsLanguage('fa')).toBe(true);
    expect(lidKnowsLanguage('en')).toBe(true);
    expect(lidKnowsLanguage('zz')).toBe(false);
  });
});
