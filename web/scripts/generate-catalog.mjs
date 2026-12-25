#!/usr/bin/env node
// Generates src/lib/models/catalog.generated.ts from verified upstream metadata.
// Inputs:
//   upstream/models.meta.json  display order / names / notes (mirrors the upstream demo)
//   upstream/probe.json        runtime-verified language lists, chunk sizes, byte sizes and SHA-256 checksums
// Run: npm run catalog
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const meta = JSON.parse(fs.readFileSync(path.join(root, 'upstream/models.meta.json'), 'utf8'));
const probe = JSON.parse(fs.readFileSync(path.join(root, 'upstream/probe.json'), 'utf8'));

/** English name, native name and direction for every base language code the runtime knows. */
const BASE = {
  en: ['English', 'English'], ru: ['Russian', 'Русский'], uk: ['Ukrainian', 'Українська'],
  es: ['Spanish', 'Español'], it: ['Italian', 'Italiano'], pt: ['Portuguese', 'Português'],
  uz: ['Uzbek', 'Oʻzbekcha'], fa: ['Persian', 'فارسی', true], km: ['Khmer', 'ខ្មែរ'],
  ar: ['Arabic', 'العربية', true], id: ['Indonesian', 'Bahasa Indonesia'], ms: ['Malay', 'Bahasa Melayu'],
  fr: ['French', 'Français'], de: ['German', 'Deutsch'], zh: ['Chinese', '中文'],
  tr: ['Turkish', 'Türkçe'], az: ['Azerbaijani', 'Azərbaycan dili'], hi: ['Hindi', 'हिन्दी'],
  mr: ['Marathi', 'मराठी'], ur: ['Urdu', 'اردو', true], pl: ['Polish', 'Polski'], cs: ['Czech', 'Čeština'],
  sk: ['Slovak', 'Slovenčina'], bg: ['Bulgarian', 'Български'], sr: ['Serbian', 'Српски'],
  hr: ['Croatian', 'Hrvatski'], bs: ['Bosnian', 'Bosanski'], sl: ['Slovenian', 'Slovenščina'],
  mk: ['Macedonian', 'Македонски'], ko: ['Korean', '한국어'], vi: ['Vietnamese', 'Tiếng Việt'],
  nl: ['Dutch', 'Nederlands'], sv: ['Swedish', 'Svenska'], no: ['Norwegian', 'Norsk'],
  da: ['Danish', 'Dansk'], is: ['Icelandic', 'Íslenska'], af: ['Afrikaans', 'Afrikaans'],
  ja: ['Japanese', '日本語'], he: ['Hebrew', 'עברית', true], kk: ['Kazakh', 'Қазақша'],
  ky: ['Kyrgyz', 'Кыргызча'], th: ['Thai', 'ไทย'], lo: ['Lao', 'ລາວ'], my: ['Burmese', 'မြန်မာ'],
  gu: ['Gujarati', 'ગુજરાતી'], bn: ['Bengali', 'বাংলা'], pa: ['Punjabi', 'ਪੰਜਾਬੀ'],
  si: ['Sinhala', 'සිංහල'], or: ['Odia', 'ଓଡ଼ିଆ'], as: ['Assamese', 'অসমীয়া'], ta: ['Tamil', 'தமிழ்'],
  te: ['Telugu', 'తెలుగు'], kn: ['Kannada', 'ಕನ್ನಡ'], ml: ['Malayalam', 'മലയാളം'], hu: ['Hungarian', 'Magyar'],
  fi: ['Finnish', 'Suomi'], et: ['Estonian', 'Eesti'], ro: ['Romanian', 'Română'], sq: ['Albanian', 'Shqip'],
  el: ['Greek', 'Ελληνικά'], ka: ['Georgian', 'ქართული'], hy: ['Armenian', 'Հայերեն'],
  yue: ['Cantonese', '廣東話'], lt: ['Lithuanian', 'Lietuvių'], lv: ['Latvian', 'Latviešu'],
  ku: ['Kurdish', 'Kurdî'], tt: ['Tatar', 'Татарча'], ba: ['Bashkir', 'Башҡортса'], mn: ['Mongolian', 'Монгол'],
  tg: ['Tajik', 'Тоҷикӣ'], tk: ['Turkmen', 'Türkmençe'], am: ['Amharic', 'አማርኛ'], be: ['Belarusian', 'Беларуская'],
  ca: ['Catalan', 'Català'], ne: ['Nepali', 'नेपाली'], sw: ['Swahili', 'Kiswahili'], tl: ['Tagalog', 'Tagalog'],
  other: ['Other / unknown', 'Other'],
};

/** Full-code overrides with region / script / dialect variants. */
const VARIANTS = {
  'uz-Cyrl': ['Uzbek (Cyrillic)', 'Ўзбекча (Кирилл)'],
  'uz-Latin-Russian': ['Uzbek (Latin + Russian)', 'Oʻzbekcha (Lotin, Rus)'],
  'ar-EG': ['Arabic (Egyptian)', 'العربية (مصر)', true],
  'ar-Levantine': ['Arabic (Levantine)', 'العربية (الشام)', true],
  'ar-Gulf': ['Arabic (Gulf)', 'العربية (الخليج)', true],
  'ar-IQ': ['Arabic (Iraqi)', 'العربية (العراق)', true],
  'ar-MA': ['Arabic (Moroccan)', 'العربية (المغرب)', true],
  'ar-DZ': ['Arabic (Algerian)', 'العربية (الجزائر)', true],
  'ar-TN': ['Arabic (Tunisian)', 'العربية (تونس)', true],
  'ar-LY': ['Arabic (Libyan)', 'العربية (ليبيا)', true],
  'ar-SD': ['Arabic (Sudanese)', 'العربية (السودان)', true],
  'ar-YE': ['Arabic (Yemeni)', 'العربية (اليمن)', true],
  'ar-MR': ['Arabic (Mauritanian)', 'العربية (موريتانيا)', true],
  'zh-Hans': ['Chinese (Simplified)', '中文（简体）'],
  'zh-Hant': ['Chinese (Traditional)', '中文（繁體）'],
  'hi-Deva': ['Hindi (Devanagari)', 'हिन्दी (देवनागरी)'],
  'mr-Deva': ['Marathi (Devanagari)', 'मराठी (देवनागरी)'],
  sr_latn: ['Serbian (Latin)', 'Srpski (Latinica)'],
  'no-Bokmål': ['Norwegian (Bokmål)', 'Norsk bokmål'],
  'no-Nynorsk': ['Norwegian (Nynorsk)', 'Norsk nynorsk'],
  'ja-Hira': ['Japanese (Hiragana)', '日本語（ひらがな）'],
  'ja-Kana': ['Japanese (Katakana)', '日本語（カタカナ）'],
  'ku-Kurmanji': ['Kurdish (Kurmanji)', 'Kurmancî'],
  'ku-Sorani': ['Kurdish (Sorani)', 'کوردیی ناوەندی', true],
};

export function describeLanguage(code) {
  const v = VARIANTS[code];
  if (v) return { code, en: v[0], native: v[1], rtl: Boolean(v[2]) };
  const base = code.split('-')[0].replace(/_latn$/, '');
  const b = BASE[base];
  if (!b) throw new Error(`No display name for language code "${code}" — add it to scripts/generate-catalog.mjs`);
  return { code, en: b[0], native: b[1], rtl: Boolean(b[2]) };
}

// ---- validate ----
const metaIds = meta.models.map((m) => m.id);
const probeIds = Object.keys(probe.models);
const missing = probeIds.filter((id) => !metaIds.includes(id));
const extra = metaIds.filter((id) => !probeIds.includes(id));
if (missing.length || extra.length) {
  throw new Error(`Model metadata mismatch. missing in meta: ${missing.join(', ') || '-'}; missing in probe: ${extra.join(', ') || '-'}`);
}

const models = meta.models.map((m, index) => {
  const p = probe.models[m.id];
  const langs = p.langs.map(describeLanguage);
  for (const l of langs) {
    if (!probe.coreAssets['tinylid.bin'].classes.includes(l.code.split('-')[0]) && !l.code.startsWith('uz') && !l.code.startsWith('ja') && !l.code.startsWith('sr')) {
      // Informational only: tinylid may know the language under another spelling.
    }
  }
  const primary = langs[0];
  return {
    id: m.id,
    file: m.file,
    gzFile: `${m.file}.gz`,
    index,
    nameEn: m.nameEn,
    nameNative: primary.native,
    gzBytes: p.gzBytes,
    rawBytes: p.rawBytes,
    sha256: p.sha256,
    chunkMs: p.chunkMs,
    featured: m.featured ?? 0,
    note: m.note ?? null,
    langs,
  };
});

const runtime = probe.runtime;
const coreAssets = probe.coreAssets;

const out = `// AUTO-GENERATED by scripts/generate-catalog.mjs — do not edit by hand.
// Source of truth: upstream/models.meta.json + upstream/probe.json (verified against TinyASR WebAssembly at the pinned revision).
/* eslint-disable */

export interface CatalogLanguage {
  code: string;
  /** English display name */
  en: string;
  /** Native-script display name */
  native: string;
  rtl: boolean;
}

export interface CatalogModel {
  id: string;
  /** Uncompressed runtime model file name (.tzf) */
  file: string;
  /** Gzip-compressed download file name (.tzf.gz) */
  gzFile: string;
  index: number;
  nameEn: string;
  nameNative: string;
  /** Size of the .tzf.gz download in bytes (upstream artifact) */
  gzBytes: number;
  /** Size of the uncompressed .tzf in bytes (what is stored locally) */
  rawBytes: number;
  /** SHA-256 of the uncompressed .tzf bytes — identical across every distribution source */
  sha256: string;
  chunkMs: number;
  featured: number;
  note: string | null;
  langs: CatalogLanguage[];
}

export const UPSTREAM = ${JSON.stringify(probe.tinyasr, null, 2)} as const;

export const RUNTIME_FILES = ${JSON.stringify(
  Object.fromEntries(Object.entries(runtime).map(([name, v]) => [name, { url: `/runtime/${name}`, sha256: v.sha256, bytes: v.bytes }])),
  null,
  2,
)} as const;

export const CORE_ASSETS = ${JSON.stringify(
  Object.fromEntries(
    Object.entries(coreAssets).map(([name, v]) => [
      name,
      { id: name, file: v.file, url: `/models/${v.file}`, sha256: v.sha256, gzBytes: v.gzBytes },
    ]),
  ),
  null,
  2,
)} as const;

export const TINYLID_CLASSES: readonly string[] = ${JSON.stringify(coreAssets['tinylid.bin'].classes)};

export const ASR_MODELS: readonly CatalogModel[] = ${JSON.stringify(models, null, 2)};
`;

const dest = path.join(root, 'src/lib/models/catalog.generated.ts');
fs.mkdirSync(path.dirname(dest), { recursive: true });
fs.writeFileSync(dest, out);
const total = models.reduce((s, m) => s + m.gzBytes, 0);
console.log(`Wrote ${path.relative(root, dest)}: ${models.length} models, ${(total / 1e6).toFixed(1)} MB total download, ${models.reduce((s, m) => s + m.langs.length, 0)} model-language entries.`);
