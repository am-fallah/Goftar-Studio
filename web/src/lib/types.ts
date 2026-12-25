// Shared domain types for Goftar Studio.

/** A recognized word (or a formatting token: "\n" / "\n\n"). Times are seconds from the start of the media. */
export interface Word {
  text: string;
  start: number;
  end: number;
  /** True when this word is written directly after the previous one (no space): Khmer syllables, CJK, punctuation glue. */
  join?: boolean;
}

/** Quality presets and the real TinyASR settings they map to. Live streaming text is always greedy (beam 1) by design. */
export type QualityMode = 'fast' | 'balanced' | 'accurate';

export const QUALITY_BEAM: Record<QualityMode, number> = { fast: 1, balanced: 2, accurate: 4 };

export type ProjectStatus = 'draft' | 'transcribing' | 'ready' | 'error';

export interface MediaSource {
  kind: 'audio' | 'video' | 'recording';
  /** Original file name (or "Live recording — <date>") */
  name: string;
  mimeType: string;
  size: number;
  /** Duration in seconds of the 16 kHz audio that was transcribed */
  duration: number;
  /** True when the source media is stored in Origin Private File System for playback after reload */
  persisted: boolean;
  /** OPFS file name (when persisted) */
  mediaKey?: string;
  /** Container of the original file, e.g. "WAV", "MP4", "MKV" (informational) */
  container?: string;
  /** True when audio had to be extracted/decoded through the FFmpeg WASM fallback */
  usedFallback?: boolean;
}

export interface Segment {
  id: string;
  start: number;
  end: number;
  /** Current text (after any user edits). Always derived from `words` when not edited. */
  text: string;
  words: Word[];
  /** True once the user edited this segment's text; second-pass refinement and re-transcription never overwrite it. */
  edited: boolean;
  /** ASR output as first produced (before edits and before refinement). */
  originalText: string;
  originalStart: number;
  originalEnd: number;
  /** 'exact': start/end come from word timestamps; 'approx': estimated (e.g. after a text edit changed the length). */
  timing: 'exact' | 'approx';
  speaker?: string;
  /** True when this segment starts a new paragraph (blank line before it in exports/editors). */
  paraBreakBefore?: boolean;
  /** Set when second-pass refinement replaced the text. */
  refined?: boolean;
}

export interface Cue {
  id: string;
  start: number;
  end: number;
  text: string;
}

export interface CueSettings {
  /** Maximum characters per subtitle line */
  maxChars: number;
  /** Maximum lines per cue (1 or 2) */
  maxLines: number;
  /** Maximum seconds per cue */
  maxDuration: number;
  /** Minimum seconds per cue */
  minDuration: number;
  /** Maximum seconds a cue stays on screen after speech ended (reading comfort) */
  hold: number;
}

export const DEFAULT_CUE_SETTINGS: CueSettings = {
  maxChars: 42,
  maxLines: 2,
  maxDuration: 7,
  minDuration: 0.8,
  hold: 0.35,
};

export interface Project {
  schema: 1;
  id: string;
  name: string;
  createdAt: number;
  updatedAt: number;
  status: ProjectStatus;
  source: MediaSource;
  language: {
    mode: 'auto' | 'manual';
    /** Language requested by the user (or the resolved language when mode = auto) */
    code: string;
    /** Language chosen by tinylid (auto mode) */
    detected?: string;
    /** tinylid probability for `detected` */
    confidence?: number;
    /** ASR's reported language for the transcript (tinyasr_file_lang / session) */
    asr?: string;
  };
  config: {
    modelId: string;
    quality: QualityMode;
    /** Vocabulary hints: words, names or a title that TinyASR should be biased towards (context biasing). */
    hints: string;
  };
  segments: Segment[];
  originalSegments: Segment[];
  transcribed: boolean;
  refined: boolean;
  /** Custom cues (null = generated automatically from segments and cueSettings) */
  cues: Cue[] | null;
  cueSettings: CueSettings;
  /** Global subtitle offset in seconds (positive = later) */
  offset: number;
  stats?: {
    words: number;
    duration: number;
    rtf?: number;
    inferenceMs?: number;
    speechSec?: number;
  };
  error?: string;
  /** Small free-form notes attached to the project */
  notes?: string;
}

/** Lightweight project row kept in the list index. */
export interface ProjectSummary {
  id: string;
  name: string;
  createdAt: number;
  updatedAt: number;
  status: ProjectStatus;
  duration: number;
  words: number;
  kind: MediaSource['kind'];
  language: string;
  snippet: string;
  hasMedia: boolean;
}

export type ExportFormat = 'txt' | 'md' | 'json' | 'csv' | 'srt' | 'vtt' | 'sbv';

export interface ExportOptions {
  format: ExportFormat;
  /** 'edited' uses the current transcript, 'original' uses the untouched ASR output (and original cues) */
  variant: 'edited' | 'original';
  /** Include timestamps in text-like formats and as a column in CSV */
  timestamps: boolean;
  /** Include speaker labels */
  speakers: boolean;
  /** Include a trailing newline / BOM-free UTF-8 output */
  baseName: string;
  /** Apply the Persian display normalization (Arabic Yeh/Kaf → Persian, optional Persian digits) */
  normalizePersian: boolean;
  persianDigits: boolean;
  /** Include word-level timings in JSON */
  includeWords: boolean;
  /** Use the custom cue list (subtitle editor) instead of generating cues */
  useEditedCues: boolean;
  /** Apply the project's global subtitle offset to exported subtitle/text timestamps */
  applyOffset: boolean;
}

export const DEFAULT_EXPORT_OPTIONS: Omit<ExportOptions, 'format' | 'baseName'> = {
  variant: 'edited',
  timestamps: true,
  speakers: true,
  normalizePersian: false,
  persianDigits: false,
  includeWords: false,
  useEditedCues: true,
  applyOffset: true,
};

/** Settings persisted in localStorage under `goftar.settings.v1`. */
export interface Settings {
  theme: 'system' | 'light' | 'dark';
  uiLang: 'en' | 'fa';
  /** Display Persian text with Persian digits (۰۱۲…) */
  persianDigits: boolean;
  /** Non-destructive display normalization: Arabic Yeh/Kaf → Persian, ZWNJ-preserving */
  normalizePersianDisplay: boolean;
  /** Default quality preset for file transcription */
  quality: QualityMode;
  /** Bundled preview packs are used first; 'auto' then falls back to the remote mirror */
  modelSourceMode: 'auto' | 'remote' | 'local';
  /** Base URL of a custom model mirror that serves `<id>.tzf.gz` files (optional) */
  customMirror: string;
  /** Include the extra GitHub raw mirror after Hugging Face */
  useGithubMirror: boolean;
  /** Maximum number of ASR models kept loaded in the worker */
  maxLoadedModels: number;
  /** Auto-detect language when a project is created */
  autoDetectLanguage: boolean;
  /** Store source media in OPFS so playback survives reloads */
  keepSourceMedia: boolean;
  /** Maximum media size (MB) to persist automatically */
  keepMediaMaxMb: number;
  /** Use multi-threaded WASM when cross-origin isolated */
  useThreads: boolean;
  /** Use relaxed SIMD builds when supported */
  useRelaxedSimd: boolean;
  /** Default cue settings for new projects */
  cue: CueSettings;
  /** Latest subtitle export format */
  lastExportFormat: ExportFormat;
  /** Show timestamps inline in the transcript editor */
  showTimestamps: boolean;
  /** Font size of the transcript editor in px */
  editorFontSize: number;
  /** Enable partial-result refinement while recording */
  liveRefine: boolean;
  /** Automatically saved language override for tinylid variants (e.g. uz-Cyrl) */
  langVariants: Record<string, string>;
  /** Set after onboarding tips were dismissed */
  onboardingDone: boolean;
}

export const DEFAULT_SETTINGS: Settings = {
  theme: 'system',
  uiLang: 'en',
  persianDigits: false,
  normalizePersianDisplay: false,
  quality: 'balanced',
  modelSourceMode: 'auto',
  customMirror: '',
  useGithubMirror: true,
  maxLoadedModels: 2,
  autoDetectLanguage: true,
  keepSourceMedia: true,
  keepMediaMaxMb: 400,
  useThreads: true,
  useRelaxedSimd: true,
  cue: DEFAULT_CUE_SETTINGS,
  lastExportFormat: 'srt',
  showTimestamps: false,
  editorFontSize: 16,
  liveRefine: true,
  langVariants: {},
  onboardingDone: false,
};
