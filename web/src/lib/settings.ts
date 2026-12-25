// App settings store: persisted in localStorage, reactive via useSyncExternalStore, and applied to <html>.

import { useSyncExternalStore } from 'react';
import { DEFAULT_SETTINGS, type Settings } from './types';
import { readJson, writeJson } from './util';

export const SETTINGS_KEY = 'goftar.settings.v1';

function load(): Settings {
  const raw = readJson<Partial<Settings>>(SETTINGS_KEY, {});
  return {
    ...DEFAULT_SETTINGS,
    ...raw,
    cue: { ...DEFAULT_SETTINGS.cue, ...(raw.cue ?? {}) },
    langVariants: { ...(raw.langVariants ?? {}) },
  };
}

let current: Settings = load();
const subs = new Set<() => void>();

export function getSettings(): Settings {
  return current;
}

export function applyDocumentSettings(s: Settings): void {
  if (typeof document === 'undefined') return;
  const root = document.documentElement;
  const prefersDark = typeof window !== 'undefined' && window.matchMedia?.('(prefers-color-scheme: dark)').matches;
  const dark = s.theme === 'dark' || (s.theme === 'system' && prefersDark);
  root.classList.toggle('dark', dark);
  root.lang = s.uiLang;
  root.dir = s.uiLang === 'fa' ? 'rtl' : 'ltr';
  root.dataset.theme = s.theme;
  root.style.colorScheme = dark ? 'dark' : 'light';
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', dark ? '#0e0f11' : '#faf9f7');
}

export function setSettings(patch: Partial<Settings>): void {
  current = {
    ...current,
    ...patch,
    ...(patch.cue ? { cue: { ...current.cue, ...patch.cue } } : {}),
    ...(patch.langVariants ? { langVariants: { ...current.langVariants, ...patch.langVariants } } : {}),
  };
  writeJson(SETTINGS_KEY, current);
  applyDocumentSettings(current);
  for (const cb of subs) cb();
}

export function resetSettings(): void {
  current = { ...DEFAULT_SETTINGS, cue: { ...DEFAULT_SETTINGS.cue }, langVariants: {} };
  writeJson(SETTINGS_KEY, current);
  applyDocumentSettings(current);
  for (const cb of subs) cb();
}

export function subscribeSettings(cb: () => void): () => void {
  subs.add(cb);
  return () => subs.delete(cb);
}

export function useSettings(): Settings {
  return useSyncExternalStore(subscribeSettings, getSettings, getSettings);
}

let mediaBound = false;
export function initSettings(): void {
  applyDocumentSettings(current);
  if (mediaBound || typeof window === 'undefined') return;
  mediaBound = true;
  try {
    window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
      if (current.theme === 'system') applyDocumentSettings(current);
    });
  } catch {
    /* older browsers */
  }
}
