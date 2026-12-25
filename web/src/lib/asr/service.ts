// ASR service: owns the engine + tinylid clients, model loading/installation, language detection and the file
// transcription pipeline (decode → detect → install/load model → chunked TinyASR file API → segments).

import { EngineClient, LidClient, type EngineInfo } from '../engine/client';
import { FILE_CHUNK_SAMPLES, type AsrWord, type LiveEvent } from '../engine/protocol';
import { baseLang, modelById, modelForLanguage, normLang, resolveLanguageForModel, type CatalogModel } from '../models/catalog';
import {
  BUNDLED_PREVIEW_MODELS,
  deleteModel,
  discardBackup,
  getBackupMeta,
  getModelData,
  getModelMeta,
  installModel,
  listInstalledModels,
  rollbackModel,
  type InstallProgress,
} from '../models/store';
import { chunkPcm, concatPcm, decodeMedia, type DecodedAudio } from '../audio/decode';
import { speechOnly } from '../audio/vad';
import type { ProbeResult } from '../audio/ffmpeg';
import { segmentsFromWords } from '../text/segment';
import { QUALITY_BEAM, type QualityMode, type Segment, type Settings } from '../types';
import { sha256Hex } from '../util';

/** tinylid check schedule (seconds of audio heard → minimum probability), same as the upstream demo. */
export const LID_AT: ReadonlyArray<readonly [number, number]> = [
  [1, 0.85],
  [2, 0.75],
  [5, 0.6],
  [10, 0.6],
  [20, 0.6],
];
/** Unsure verdicts replace the remembered language only from this probability (upstream LID_MOVE). */
export const LID_MOVE = 0.4;
export const LAST_LANG_KEY = 'goftar.lastLang.v1';

export function getLastLang(): string | null {
  try {
    return localStorage.getItem(LAST_LANG_KEY);
  } catch {
    return null;
  }
}

export function saveLastLang(lang: string): void {
  try {
    localStorage.setItem(LAST_LANG_KEY, lang);
  } catch {
    /* ignore */
  }
}

export interface LangScore {
  lang: string;
  p: number;
}

/**
 * Restrict raw tinylid class probabilities to the language codes the available models can recognize and return them
 * ranked. Spelling variants are matched by base language (tinylid's "uz" counts for "uz-Latn").
 */
export function rankClassProbs(lid: LidClient, probs: Float32Array, candidateCodes: string[]): LangScore[] {
  const cands = candidateCodes.map((c) => ({ code: c, n: normLang(c), b: baseLang(c) }));
  const scores = new Map<string, number>();
  for (let i = 0; i < lid.langs.length && i < probs.length; i++) {
    const p = probs[i];
    if (!(p > 0)) continue;
    const cls = normLang(lid.langs[i]);
    const cb = baseLang(cls);
    let hit = cands.find((c) => c.n === cls);
    if (!hit) hit = cands.find((c) => c.b === cb);
    if (!hit) continue;
    scores.set(hit.code, (scores.get(hit.code) ?? 0) + p);
  }
  return [...scores.entries()].map(([lang, p]) => ({ lang, p })).sort((a, b) => b.p - a.p);
}

/** First `maxSec` seconds of PCM across chunks (for LID we never need more than ~90 s). */
export function sampleForLid(chunks: Float32Array[], maxSec = 90): Float32Array {
  return concatPcm(chunks, Math.floor(maxSec * 16000));
}

export interface AvailableModels {
  /** Model ids usable offline right now: installed in IndexedDB or bundled with the app */
  ids: string[];
  /** Every language code those models can recognize */
  codes: string[];
  candidatesCsv: string;
}

export interface RunFileOptions {
  file: Blob;
  name: string;
  mimeType?: string;
  settings: Settings;
  languageMode: 'auto' | 'manual';
  /** Language code chosen by the user in manual mode */
  manualLang?: string;
  /** Explicit model id (manual mode); otherwise derived from the language */
  modelId?: string;
  quality: QualityMode;
  hints?: string;
  signal?: AbortSignal;
  forceFallback?: boolean;
  streamIndex?: number;
  probe?: ProbeResult;
  onStage?: (stage: string, detail?: string) => void;
  onDecodeProgress?: (fraction: number) => void;
  /** Streaming partial results: word pieces as each chunk finishes (used for checkpointing long files). */
  onPieces?: (pieces: AsrWord[][]) => void;
  onTranscribeProgress?: (meta: { position: number; progress: number; rtf: number }) => void;
  onModelProgress?: (p: InstallProgress) => void;
  onLid?: (info: { top: LangScore[]; sec: number; minP: number; sure: boolean }) => void;
  /** Reuse already-decoded audio (batch pipeline decodes with its own progress UI) instead of decoding again */
  predecoded?: {
    chunks: Float32Array[];
    totalSamples: number;
    meta?: Pick<DecodedAudio, 'totalSamples' | 'duration' | 'usedFallback' | 'container' | 'streams' | 'streamIndex'>;
  };
  /** Second-pass refinement never releases the caller's chunks */
  releaseChunks?: boolean;
}

export interface RunFileResult {
  decoded: Pick<DecodedAudio, 'totalSamples' | 'duration' | 'usedFallback' | 'container' | 'streams' | 'streamIndex'>;
  modelId: string;
  lang: string;
  languageMode: 'auto' | 'manual';
  detected?: string;
  confidence?: number;
  asrLang: string;
  pieces: AsrWord[][];
  segments: Segment[];
  rtf: number;
  inferenceMs: number;
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

class AsrService {
  engine: EngineClient | null = null;
  lid: LidClient | null = null;
  private key: string | null = null;
  private lidFailed = false;
  private loadingModels = new Map<string, Promise<void>>();
  private live = new Set<(level: string, message: string) => void>();

  onLog(cb: (level: string, message: string) => void): () => void {
    this.live.add(cb);
    return () => this.live.delete(cb);
  }

  /** Initialize (or reconfigure) the engine and LID workers for the given settings. */
  async ensureReady(settings: Settings): Promise<{ engine: EngineClient; lid: LidClient | null }> {
    const key = JSON.stringify({ t: settings.useThreads, r: settings.useRelaxedSimd, m: settings.maxLoadedModels });
    if (this.engine && this.key !== key) {
      this.engine.terminate();
      this.lid?.terminate();
      this.engine = null;
      this.lid = null;
      this.lidFailed = false;
      this.loadingModels.clear();
    }
    if (!this.engine) {
      const engine = new EngineClient(settings);
      const lid = new LidClient(settings);
      engine.onLog((level, message) => {
        if (level !== 'info') console.warn(`[asr] ${message}`);
        for (const cb of this.live) cb(level, message);
      });
      this.engine = engine;
      this.lid = lid;
      this.key = key;
    }
    const engine = this.engine;
    await engine.init();
    const lid = this.lid;
    if (lid && !this.lidFailed && lid.state !== 'ready') {
      try {
        await lid.init();
      } catch (err) {
        this.lidFailed = true;
        this.lid = null;
        console.warn('[lid] tinylid unavailable:', errMessage(err));
      }
    }
    return { engine, lid: this.lid && this.lid.state === 'ready' ? this.lid : null };
  }

  engineInfo(): EngineInfo | null {
    return this.engine?.info ?? null;
  }

  /** Models usable offline now: installed in IndexedDB plus the bundled preview packs. */
  async availableModels(): Promise<AvailableModels> {
    const installed = await listInstalledModels().catch(() => []);
    const ids = [...new Set([...installed.map((m) => m.id), ...BUNDLED_PREVIEW_MODELS])].filter((id) => modelById(id));
    const codes: string[] = [];
    const seen = new Set<string>();
    for (const id of ids) {
      const m = modelById(id)!;
      for (const l of m.langs) {
        const n = normLang(l.code);
        if (!seen.has(n)) {
          seen.add(n);
          codes.push(l.code);
        }
      }
    }
    return { ids, codes, candidatesCsv: codes.join(',') };
  }

  /** Unload a model from the worker (if loaded) so the next use picks up an updated revision. */
  async unloadModel(modelId: string): Promise<void> {
    if (!this.engine?.loaded.has(modelId)) return;
    try {
      await this.engine.unloadModel(modelId);
    } catch (err) {
      console.warn(`[models] could not unload ${modelId}: ${errMessage(err)}`);
    }
  }

  /** Load a model into the worker, installing (bundled copy first, then remote mirrors) when needed. */
  async ensureModel(modelId: string, settings: Settings, onProgress?: (p: InstallProgress) => void, signal?: AbortSignal): Promise<void> {
    const engine = this.engine;
    if (!engine) throw new Error('ASR engine is not initialized');
    await engine.init();
    if (engine.loaded.has(modelId)) return;
    const inflight = this.loadingModels.get(modelId);
    if (inflight) return inflight;
    const task = (async () => {
      const model = modelById(modelId);
      if (!model) throw new Error(`Unknown model "${modelId}".`);
      let data: ArrayBuffer | null = null;
      const meta = await getModelMeta(modelId).catch(() => null);
      if (meta) {
        data = await getModelData(modelId).catch(() => null);
        if (data) {
          // Verify against the hash recorded at install/update time; updated packs carry a newer verified hash than
          // the catalog pin, and pinned packs carry the same hash as the catalog.
          const ok = data.byteLength === meta.rawBytes && (await sha256Hex(data)) === meta.sha256;
          if (!ok) {
            console.warn(`[models] stored ${modelId} failed verification; removing and reinstalling`);
            await deleteModel(modelId).catch(() => undefined);
            data = null;
          }
        }
      }
      if (!data) {
        await installModel(model, settings, (p) => onProgress?.(p), signal);
        data = await getModelData(modelId);
        if (!data) throw new Error(`Model ${modelId} was installed but could not be read back from storage.`);
      }
      if (signal?.aborted) throw new DOMException('cancelled', 'AbortError');
      try {
        await engine.loadModel(modelId, data);
        // The updated revision loaded successfully: the previous copy is no longer needed for rollback.
        await discardBackup(modelId).catch(() => undefined);
      } catch (loadErr) {
        const backup = await getBackupMeta(modelId).catch(() => null);
        if (!backup) throw loadErr;
        console.warn(`[models] ${modelId} failed to load; rolling back to the previous version`);
        const restored = await rollbackModel(modelId).catch(() => null);
        const prevData = restored ? await getModelData(modelId).catch(() => null) : null;
        if (!restored || !prevData) throw loadErr;
        await engine.loadModel(modelId, prevData);
      }
    })();
    this.loadingModels.set(modelId, task);
    try {
      await task;
    } finally {
      this.loadingModels.delete(modelId);
    }
  }

  /** Raw tinylid probabilities for a speech-only clip (already trimmed). */
  async probsFor(lid: LidClient, speech: Float32Array): Promise<Float32Array | null> {
    if (!speech.length) return null;
    return lid.probs(speech.slice(0, Math.min(speech.length, 30 * 16000)));
  }

  /** Run the whole file pipeline. */
  async runFile(opts: RunFileOptions): Promise<RunFileResult> {
    const { settings, signal } = opts;
    const { engine, lid } = await this.ensureReady(settings);
    const stage = (s: string, d?: string) => opts.onStage?.(s, d);

    let decoded: Pick<DecodedAudio, 'totalSamples' | 'duration' | 'usedFallback' | 'container' | 'streams' | 'streamIndex'>;
    let sourceChunks: Float32Array[];
    const release = opts.releaseChunks !== false;
    if (opts.predecoded) {
      sourceChunks = opts.predecoded.chunks;
      decoded = opts.predecoded.meta ?? {
        totalSamples: opts.predecoded.totalSamples,
        duration: opts.predecoded.totalSamples / 16000,
        usedFallback: false,
        container: 'PCM',
      };
    } else {
      stage('decoding');
      const d = await decodeMedia(opts.file, opts.name, {
        forceFallback: opts.forceFallback,
        streamIndex: opts.streamIndex,
        probe: opts.probe,
        signal,
        onStage: (s, detail) => stage(s === 'extracting' ? 'extracting' : s, detail),
        onProgress: (f) => opts.onDecodeProgress?.(f),
      });
      sourceChunks = d.chunks;
      decoded = d;
    }
    if (!decoded.totalSamples) throw new Error('The file contains no audio.');
    if (signal?.aborted) throw new DOMException('cancelled', 'AbortError');

    let modelId: string;
    let lang: string;
    let detected: string | undefined;
    let confidence: number | undefined;
    const avail = await this.availableModels();

    if (opts.languageMode === 'manual') {
      if (opts.modelId) {
        const m = modelById(opts.modelId);
        if (!m) throw new Error(`Unknown model "${opts.modelId}".`);
        modelId = m.id;
        lang = (opts.manualLang && resolveLanguageForModel(m, opts.manualLang)) || m.langs[0].code;
      } else if (opts.manualLang) {
        const hit = modelForLanguage(opts.manualLang);
        if (!hit) throw new Error(`No TinyASR model supports the language "${opts.manualLang}".`);
        modelId = hit.model.id;
        lang = hit.lang;
      } else {
        throw new Error('Choose a language, or switch to automatic language detection.');
      }
    } else {
      stage('detecting');
      let sure: LangScore | null = null;
      let first: LangScore | null = null;
      const sample = sampleForLid(sourceChunks, 90);
      const sp = speechOnly(sample);
      const spSec = sp.length / 16000;
      if (spSec >= 0.5 && lid && avail.codes.length) {
        const windows: Array<readonly [number, number]> = [[Math.min(30, spSec), 0.6], ...[...LID_AT].reverse()];
        for (const [sec, minP] of windows) {
          if (sec < 0.5) continue;
          if (signal?.aborted) throw new DOMException('cancelled', 'AbortError');
          const clip = sp.subarray(0, Math.min(sp.length, Math.floor(sec * 16000)));
          const probs = await this.probsFor(lid, clip);
          if (!probs) continue;
          const ranked = rankClassProbs(lid, probs, avail.codes);
          if (!ranked.length) continue;
          const top = ranked[0];
          const isSure = top.p >= minP;
          opts.onLid?.({ top: ranked.slice(0, 5), sec, minP, sure: isSure });
          if (!first) first = top;
          if (isSure) {
            sure = top;
            break;
          }
        }
      }
      if (sure) {
        detected = sure.lang;
        confidence = sure.p;
        saveLastLang(sure.lang);
      } else if (first && first.p >= LID_MOVE) {
        detected = first.lang;
        confidence = first.p;
      } else {
        // Not enough evidence: use the remembered language when an available model supports it.
        const last = getLastLang();
        const lastIn = last ? avail.codes.find((c) => baseLang(c) === baseLang(last)) : undefined;
        detected = lastIn ?? avail.codes.find((c) => baseLang(c) === 'en') ?? avail.codes.find((c) => baseLang(c) === 'fa') ?? avail.codes[0] ?? 'en';
        confidence = first?.p ?? 0;
      }
      const hit = modelForLanguage(detected);
      if (!hit) throw new Error(`No TinyASR model recognizes the detected language "${detected}".`);
      modelId = hit.model.id;
      lang = hit.lang;
    }

    stage('model', modelId);
    await this.ensureModel(modelId, settings, opts.onModelProgress, signal);
    if (signal?.aborted) throw new DOMException('cancelled', 'AbortError');

    stage('transcribing');
    const beam = QUALITY_BEAM[opts.quality] ?? 4;
    const chunks = chunkPcm(sourceChunks, FILE_CHUNK_SAMPLES, { signal, release });
    const res = await engine.transcribeFile(
      { modelId, lang, beam, hints: opts.hints, totalSamples: decoded.totalSamples, signal },
      chunks,
      {
        onPieces: (p) => opts.onPieces?.(p),
        onProgress: (meta) => opts.onTranscribeProgress?.({ position: meta.position, progress: meta.progress, rtf: meta.rtf }),
      },
    );
    const segments = segmentsFromWords(res.pieces.flat());
    return {
      decoded,
      modelId,
      lang,
      languageMode: opts.languageMode,
      detected,
      confidence,
      asrLang: res.lang || lang,
      pieces: res.pieces,
      segments,
      rtf: res.rtf,
      inferenceMs: res.inferenceMs,
    };
  }

  /** Second-pass refinement over recorded 16 kHz chunks: beam 4 file decode + paragraph model. */
  async refinePcm(chunks: Float32Array[], totalSamples: number, modelId: string, lang: string, hints: string | undefined, signal?: AbortSignal): Promise<{ segments: Segment[]; rtf: number; inferenceMs: number }> {
    const engine = this.engine;
    if (!engine) throw new Error('ASR engine is not initialized');
    const beam = QUALITY_BEAM.accurate;
    const res = await engine.transcribeFile(
      { modelId, lang, beam, hints, totalSamples, signal },
      chunkPcm(chunks.slice(), FILE_CHUNK_SAMPLES, { signal, release: false }),
    );
    return { segments: segmentsFromWords(res.pieces.flat()), rtf: res.rtf, inferenceMs: res.inferenceMs };
  }
}

export const asrService = new AsrService();

/** Aggregate live events into paragraph-structured word lists (mirrors the upstream event semantics). */
export interface LiveWords {
  paras: AsrWord[][];
  open: AsrWord[];
  tail: AsrWord[];
}

export function applyLiveEvents(state: LiveWords, events: LiveEvent[], reset = false): LiveWords {
  let paras = reset ? [] : state.paras.slice();
  let open = reset ? [] : state.open;
  let tail = reset ? [] : state.tail;
  const ensurePara = () => {
    if (!paras.length) paras = [[]];
  };
  for (const e of events) {
    if (!e || typeof e !== 'object') continue;
    if (e.type === 'commit') {
      ensurePara();
      paras = [...paras.slice(0, -1), [...paras[paras.length - 1], ...(e.words ?? [])]];
      open = [];
      tail = [];
    } else if (e.type === 'replace') {
      paras = [...paras.slice(0, -1), [...(e.words ?? [])]];
      open = [];
      tail = [];
    } else if (e.type === 'partial') {
      open = e.open ?? [];
      tail = e.tail ?? [];
    }
  }
  return { paras, open, tail };
}

/** Flatten live words into a single word stream, appending any still-open words at the end. */
export function flattenLiveWords(state: LiveWords, includeOpen = true): AsrWord[] {
  const out: AsrWord[] = [];
  for (const p of state.paras) out.push(...p);
  if (includeOpen) {
    if (state.open.length) out.push(...state.open);
    if (state.tail.length) out.push(...state.tail);
  }
  return out;
}

export type { CatalogModel };
