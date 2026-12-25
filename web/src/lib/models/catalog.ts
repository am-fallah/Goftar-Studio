// Catalog helpers: language lookup, model selection, LID candidate lists and display names.
import {
  ASR_MODELS,
  TINYLID_CLASSES,
  UPSTREAM,
  CORE_ASSETS,
  RUNTIME_FILES,
  type CatalogLanguage,
  type CatalogModel,
} from './catalog.generated';

export { ASR_MODELS, TINYLID_CLASSES, UPSTREAM, CORE_ASSETS, RUNTIME_FILES };
export type { CatalogLanguage, CatalogModel };

export const normLang = (code: string | null | undefined): string =>
  (code ?? '').trim().replace(/_/g, '-').toLowerCase();

export const baseLang = (code: string): string => normLang(code).split('-')[0];

/** Every distinct language code that any TinyASR model can recognize, in catalog order. */
export const ALL_LANGUAGES: CatalogLanguage[] = (() => {
  const seen = new Set<string>();
  const out: CatalogLanguage[] = [];
  for (const m of ASR_MODELS) {
    for (const l of m.langs) {
      const key = normLang(l.code);
      if (seen.has(key)) continue;
      seen.add(key);
      out.push(l);
    }
  }
  return out;
})();

const LANG_BY_CODE = new Map(ALL_LANGUAGES.map((l) => [normLang(l.code), l]));

export function languageInfo(code: string): CatalogLanguage | undefined {
  return LANG_BY_CODE.get(normLang(code));
}

const RTL_BASES = new Set(['fa', 'ar', 'he', 'ur', 'ku', 'yue', 'ps', 'sd', 'ug', 'yi', 'dv']);

export function isRtlLanguage(code: string | null | undefined): boolean {
  if (!code) return false;
  const l = languageInfo(code);
  if (l) return l.rtl;
  return RTL_BASES.has(baseLang(code));
}

export function languageName(code: string, uiLang: 'en' | 'fa' = 'en'): string {
  const info = languageInfo(code);
  if (!info) return code;
  if (uiLang === 'fa') {
    const fa = PERSIAN_LANG_NAMES[normLang(code)] ?? PERSIAN_LANG_NAMES[baseLang(code)];
    if (fa) return fa;
  }
  return info.en;
}

/** Persian names for languages (used when the UI is Persian). */
const PERSIAN_LANG_NAMES: Record<string, string> = {
  en: 'انگلیسی', ru: 'روسی', uk: 'اوکراینی', es: 'اسپانیایی', it: 'ایتالیایی', pt: 'پرتغالی',
  uz: 'ازبکی', 'uz-cyrl': 'ازبکی (سیریلیک)', 'uz-latin-russian': 'ازبکی (لاتین و روسی)',
  fa: 'فارسی', km: 'خمری', ar: 'عربی', 'ar-eg': 'عربی (مصری)', 'ar-levantine': 'عربی (شامی)',
  'ar-gulf': 'عربی (خلیجی)', 'ar-iq': 'عربی (عراقی)', 'ar-ma': 'عربی (مراکشی)', 'ar-dz': 'عربی (الجزایری)',
  'ar-tn': 'عربی (تونسی)', 'ar-ly': 'عربی (لیبیایی)', 'ar-sd': 'عربی (سودانی)', 'ar-ye': 'عربی (یمنی)',
  'ar-mr': 'عربی (موریتانیایی)', id: 'اندونزیایی', ms: 'مالایی', fr: 'فرانسوی', de: 'آلمانی',
  zh: 'چینی', 'zh-hans': 'چینی (ساده‌شده)', 'zh-hant': 'چینی (سنتی)', tr: 'ترکی', az: 'آذربایجانی',
  hi: 'هندی', 'hi-deva': 'هندی (دوناگری)', mr: 'مراتی', 'mr-deva': 'مراتی (دوناگری)', ur: 'اردو',
  pl: 'لهستانی', cs: 'چکی', sk: 'اسلواکی', bg: 'بلغاری', sr: 'صربی', sr_latn: 'صربی (لاتین)',
  hr: 'کروات', bs: 'بوسنیایی', sl: 'اسلوونیایی', mk: 'مقدونی', ko: 'کره‌ای', vi: 'ویتنامی',
  nl: 'هلندی', sv: 'سوئدی', no: 'نروژی', 'no-bokmål': 'نروژی (بوکمول)', 'no-nynorsk': 'نروژی (نینورسک)',
  da: 'دانمارکی', is: 'ایسلندی', af: 'آفریقایی', ja: 'ژاپنی', 'ja-hira': 'ژاپنی (هیراگانا)',
  'ja-kana': 'ژاپنی (کاتاکانا)', he: 'عبری', kk: 'قزاقی', ky: 'قرقیزی', th: 'تایلندی', lo: 'لائوسی',
  my: 'برمه‌ای', gu: 'گجراتی', bn: 'بنگالی', pa: 'پنجابی', si: 'سینهالی', or: 'اودیا', as: 'آسامی',
  ta: 'تامیلی', te: 'تلوگو', kn: 'کانادا', ml: 'مالایالامی', hu: 'مجاری', fi: 'فینلاندی', et: 'استونیایی',
  ro: 'رومانیایی', sq: 'آلبانیایی', el: 'یونانی', ka: 'گرجی', hy: 'ارمنی', yue: 'کانتونی',
  lt: 'لیتوانیایی', lv: 'لتونیایی', ku: 'کردی', 'ku-kurmanji': 'کردی (کرمانجی)', 'ku-sorani': 'کردی (سورانی)',
  tt: 'تاتاری', ba: 'باشقیری', mn: 'مغولی', tg: 'تاجیکی', tk: 'ترکمنی', am: 'امهری', be: 'بلاروسی',
};

export function modelById(id: string | null | undefined): CatalogModel | undefined {
  if (!id) return undefined;
  return ASR_MODELS.find((m) => m.id === id);
}

/** Map a language code tinylid/tinyasr reported to a code the model actually accepts. */
export function resolveLanguageForModel(model: CatalogModel, code: string): string | null {
  const want = normLang(code);
  const exact = model.langs.find((l) => normLang(l.code) === want);
  if (exact) return exact.code;
  const base = want.split('-')[0];
  const byBase = model.langs.find((l) => baseLang(l.code) === base);
  return byBase ? byBase.code : null;
}

/** Pick the preferred model for a language code (exact variant first, then base language). */
export function modelForLanguage(code: string): { model: CatalogModel; lang: string } | null {
  const want = normLang(code);
  const exact = ASR_MODELS.find((m) => m.langs.some((l) => normLang(l.code) === want));
  if (exact) return { model: exact, lang: resolveLanguageForModel(exact, want)! };
  const base = want.split('-')[0];
  const byBase = ASR_MODELS.find((m) => m.langs.some((l) => baseLang(l.code) === base));
  if (byBase) return { model: byBase, lang: resolveLanguageForModel(byBase, base)! };
  return null;
}

/** All models that can recognize the given language code. */
export function modelsForLanguage(code: string): CatalogModel[] {
  const want = normLang(code);
  const base = want.split('-')[0];
  return ASR_MODELS.filter((m) => m.langs.some((l) => normLang(l.code) === want || baseLang(l.code) === base));
}

/** The language code a model should be called with for a base code from tinylid (applies the user's variant preference). */
export function preferredVariant(model: CatalogModel, code: string, variants: Record<string, string>): string {
  return resolveLanguageForModel(model, variants[code] ?? code) ?? model.langs[0].code;
}

/**
 * Candidate list for tinylid_detect: every language of the given models, comma-separated, without duplicates.
 * Base codes come first so tinylid's spelling variants ("uz", "no", "ja") resolve predictably.
 */
export function lidCandidates(modelIds: string[]): string {
  const codes: string[] = [];
  const seen = new Set<string>();
  for (const id of modelIds) {
    const m = modelById(id);
    if (!m) continue;
    for (const l of m.langs) {
      const key = normLang(l.code);
      if (!seen.has(key)) {
        seen.add(key);
        codes.push(l.code);
      }
    }
  }
  return codes.join(',');
}

/** All languages across every model (for the "show all supported languages" view). */
export function allModelLanguageCodes(): string[] {
  return ALL_LANGUAGES.map((l) => l.code);
}

/** tinylid's own class list (informational; debugging the LID panel). */
export function tinylidClassList(): readonly string[] {
  return TINYLID_CLASSES;
}

/** Language code tinylid reports → a base code its classes use. */
export function lidKnowsLanguage(code: string): boolean {
  const b = baseLang(code);
  return TINYLID_CLASSES.includes(b) || TINYLID_CLASSES.includes(normLang(code));
}
