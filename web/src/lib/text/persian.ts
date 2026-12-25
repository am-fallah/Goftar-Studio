// Non-destructive Persian text handling. The ASR output is always stored untouched; these transforms are applied
// only for display/export when the user enables them, so the original transcript stays intact for search, diffing
// and "original vs edited" exports.

export const ZWNJ = '\u200c';

/**
 * Display normalization for Persian/Arabic script:
 *  - Arabic Yeh (ي U+064A) and Alef Maksura (ى U+0649) → Persian Yeh (ی U+06CC)
 *  - Arabic Kaf (ك U+0643) → Persian Keheh (ک U+06A9)
 *  - Kashida / tatweel (ـ U+0640) removed
 * ZWNJ (U+200C, half-space) is preserved, as are all other characters and punctuation.
 */
export function normalizePersianText(text: string): string {
  if (!text) return text;
  return text.replace(/[\u064A\u0649]/g, '\u06CC').replace(/\u0643/g, '\u06A9').replace(/\u0640/g, '');
}

/**
 * Replace digits with Persian digits (۰۱۲۳۴۵۶۷۸۹). Handles both ASCII digits and Arabic-Indic digits (٠-٩).
 */
export function toPersianDigits(text: string): string {
  if (!text) return text;
  return text.replace(/[0-9\u0660-\u0669]/g, (ch) => {
    const n = ch >= '0' && ch <= '9' ? ch.charCodeAt(0) - 48 : ch.charCodeAt(0) - 0x0660;
    return String.fromCharCode(0x06f0 + n);
  });
}

export interface TextStyleOptions {
  normalizePersian?: boolean;
  persianDigits?: boolean;
}

/** Apply the enabled non-destructive display/export transforms, in order. */
export function applyTextStyle(text: string, opts: TextStyleOptions): string {
  let out = text;
  if (opts.normalizePersian) out = normalizePersianText(out);
  if (opts.persianDigits) out = toPersianDigits(out);
  return out;
}

const PERSIAN_RE = /[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]/;

/** True when the text contains Arabic-script (Persian, Arabic, Urdu, …) characters. */
export function containsPersian(text: string): boolean {
  return PERSIAN_RE.test(text);
}

/** Dominant direction of a string: RTL when the first strong character is an Arabic-script letter. */
export function detectTextDirection(text: string): 'rtl' | 'ltr' {
  for (const ch of text) {
    if (/\s/.test(ch) || /[0-9\p{P}\p{S}]/u.test(ch)) continue;
    if (PERSIAN_RE.test(ch)) return 'rtl';
    if (/\p{L}/u.test(ch)) return 'ltr';
  }
  return 'ltr';
}

/** Text direction for a whole transcript (majority of strong characters). */
export function detectScriptLanguage(text: string): 'fa' | 'ar' | 'ur' | 'he' | 'other' | 'ltr' {
  const sample = text.slice(0, 4000);
  let fa = 0;
  let ar = 0;
  let he = 0;
  for (const ch of sample) {
    if (ch === 'پ' || ch === 'چ' || ch === 'ژ' || ch === 'گ' || ch === 'ک' || ch === 'ی') fa++;
    else if (ch === 'ك' || ch === 'ي' || ch === 'ة' || ch === 'ى') ar++;
    else if (/[\u0590-\u05FF]/.test(ch)) he++;
  }
  if (he > fa + ar) return 'he';
  if (fa + ar === 0) return 'ltr';
  return fa >= ar ? 'fa' : 'ar';
}
