// Live microphone controller: mic capture → chunked streaming into TinyASR's session API → live words, optional
// tinylid auto language switching (with replay), pause/resume, stop, and a second-pass beam-4 refinement over the
// recorded audio. Runs as a module singleton so a recording survives page navigation.

import type { AsrWord } from '../engine/protocol';
import { MicCapture } from '../audio/capture';
import { dbfs, peak } from '../audio/resample';
import { speechOnly } from '../audio/vad';
import { concatPcm } from '../audio/decode';
import { encodeWavPcm16 } from '../audio/wav';
import { baseLang, modelById, modelForLanguage, resolveLanguageForModel } from '../models/catalog';
import type { InstallProgress } from '../models/store';
import { refineSegments, segmentsFromWords } from '../text/segment';
import { QUALITY_BEAM, type QualityMode, type Segment, type Settings } from '../types';
import { formatBytes, uid } from '../util';
import {
  asrService,
  applyLiveEvents,
  flattenLiveWords,
  getLastLang,
  LID_AT,
  LID_MOVE,
  rankClassProbs,
  saveLastLang,
  type AvailableModels,
  type LangScore,
  type LiveWords,
} from './service';

export type LiveStatus = 'idle' | 'starting' | 'listening' | 'paused' | 'stopping' | 'refining' | 'done' | 'error';

export interface LiveState {
  status: LiveStatus;
  error: string | null;
  notice: string | null;
  /** Smoothed level 0..1 for the meter */
  level: number;
  /** Recent chunk peaks for the waveform bars */
  levels: number[];
  dbfs: number;
  elapsedSamples: number;
  elapsedSec: number;
  language: string;
  modelId: string;
  auto: boolean;
  hints: string;
  lid: { top: LangScore[]; sec: number; minP: number; sure: boolean } | null;
  paras: AsrWord[][];
  open: AsrWord[];
  tail: AsrWord[];
  refining: boolean;
  rtf?: number;
  refined?: { changed: number; ms: number } | null;
  finalizing: boolean;
}

const HISTORY = 80;

function initialState(): LiveState {
  return {
    status: 'idle',
    error: null,
    notice: null,
    level: 0,
    levels: [],
    dbfs: -120,
    elapsedSamples: 0,
    elapsedSec: 0,
    language: '',
    modelId: '',
    auto: true,
    hints: '',
    lid: null,
    paras: [],
    open: [],
    tail: [],
    refining: false,
    finalizing: false,
  };
}

export interface LiveStartOptions {
  settings: Settings;
  auto: boolean;
  modelId?: string;
  lang?: string;
  hints?: string;
}

export interface LiveResult {
  segments: Segment[];
  originalSegments: Segment[];
  language: { mode: 'auto' | 'manual'; code: string; detected?: string; confidence?: number; asr?: string };
  modelId: string;
  quality: QualityMode;
  hints: string;
  chunks: Float32Array[];
  totalSamples: number;
  duration: number;
  rtf: number;
  inferenceMs: number;
  refined: { changed: number; ms: number } | null;
  wav: Blob;
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function isAbort(err: unknown): boolean {
  return err instanceof DOMException && err.name === 'AbortError';
}

export class LiveController {
  private state: LiveState = initialState();
  private subs = new Set<() => void>();
  private chunks: Float32Array[] = [];
  private totalSamples = 0;
  private liveWords: LiveWords = { paras: [], open: [], tail: [] };
  private capture: MicCapture | null = null;
  private sessionId: string | null = null;
  private runId = 0;
  private settings: Settings | null = null;
  private abort: AbortController | null = null;
  private auto = false;
  private cands: AvailableModels = { ids: [], codes: [], candidatesCsv: '' };
  private currentLang = '';
  private currentModelId = '';
  private rawMic = true;
  private silenceHeard = 0;
  private silencePeak = 0;
  private silenceNoticeGiven = false;
  private lidConfirmed = false;
  private lidStep = 0;
  private lidTask: Promise<void> | null = null;
  private levelsRing: number[] = [];
  private stopPromise: Promise<LiveResult | null> | null = null;
  private result: LiveResult | null = null;

  subscribe = (cb: () => void): (() => void) => {
    this.subs.add(cb);
    return () => this.subs.delete(cb);
  };

  getState = (): LiveState => this.state;

  getResult(): LiveResult | null {
    return this.result;
  }

  private set(patch: Partial<LiveState>): void {
    this.state = { ...this.state, ...patch };
    for (const cb of this.subs) cb();
  }

  private installNotice(p: InstallProgress): string {
    const name = modelById(p.modelId)?.nameEn ?? p.modelId;
    if (p.phase === 'download') {
      return `Downloading ${name}… ${formatBytes(p.loaded)} / ${formatBytes(p.total)} (${p.sourceLabel})`;
    }
    if (p.phase === 'store' || p.phase === 'verify' || p.phase === 'decompress') return `Verifying and installing ${name}…`;
    return `Preparing ${name}…`;
  }

  /** Start a new recording. Resolves once the microphone is live and the session is listening. */
  async start(opts: LiveStartOptions): Promise<void> {
    const st = this.state.status;
    if (st === 'starting' || st === 'listening' || st === 'paused' || st === 'stopping' || st === 'refining') return;
    this.resetInternal();
    const runId = ++this.runId;
    this.settings = opts.settings;
    this.abort = new AbortController();
    this.auto = opts.auto;
    this.setState({
      ...initialState(),
      status: 'starting',
      auto: opts.auto,
      hints: opts.hints?.trim() ?? '',
    });

    try {
      const { engine } = await asrService.ensureReady(opts.settings);
      this.cands = await asrService.availableModels();
      let lang: string;
      let modelId: string;
      if (opts.auto) {
        const last = getLastLang();
        const remembered = last ? this.cands.codes.find((c) => baseLang(c) === baseLang(last)) : undefined;
        lang = remembered ?? this.cands.codes.find((c) => baseLang(c) === 'en') ?? this.cands.codes.find((c) => baseLang(c) === 'fa') ?? this.cands.codes[0];
        const hit = modelForLanguage(lang);
        if (!hit) throw new Error('No language models are available. Install a model on the Models page first.');
        modelId = hit.model.id;
        lang = hit.lang;
      } else {
        const m = modelById(opts.modelId);
        if (!m) throw new Error('Choose a language model before recording.');
        modelId = m.id;
        lang = (opts.lang && resolveLanguageForModel(m, opts.lang)) || m.langs[0].code;
      }
      this.currentLang = lang;
      this.currentModelId = modelId;
      await asrService.ensureModel(modelId, opts.settings, (p) => this.set({ notice: this.installNotice(p) }), this.abort.signal);
      if (runId !== this.runId) return;
      // Refresh candidates: a model may have just been installed.
      this.cands = await asrService.availableModels();

      this.capture = await MicCapture.open({
        raw: true,
        onChunk: (c) => this.onMicChunk(c),
        onEnded: () => this.onDeviceEnded(),
      });
      if (runId !== this.runId) {
        await this.capture.close();
        this.capture = null;
        return;
      }
      this.rawMic = true;
      this.silenceHeard = 0;
      this.silencePeak = 0;
      this.silenceNoticeGiven = false;
      this.lidConfirmed = false;
      this.lidStep = 0;

      const sid = uid('live');
      this.sessionId = sid;
      this.liveWords = { paras: [], open: [], tail: [] };
      engine.bindLiveSession(sid, { onEvents: (e) => this.onEvents(sid, e), onFinal: (e) => this.onFinalEvents(sid, e) });
      const replayEvents = await engine.liveStart({
        sessionId: sid,
        modelId,
        lang,
        beam: QUALITY_BEAM.fast,
        lowCpu: true,
        hints: opts.hints?.trim() || undefined,
      });
      if (runId !== this.runId) return;
      this.applyEvents(replayEvents, true);
      this.set({
        status: 'listening',
        language: lang,
        modelId,
        notice: opts.auto ? `Listening… (${lang}, detecting the language)` : null,
      });
    } catch (err) {
      if (runId !== this.runId || isAbort(err)) {
        this.set({ status: 'idle', notice: null });
        return;
      }
      await this.closeCapture();
      this.set({ status: 'error', error: errMessage(err) });
    }
  }

  /** Abort a start that is still installing a model or opening the microphone. */
  cancelStart(): void {
    if (this.state.status !== 'starting') return;
    this.runId++;
    this.abort?.abort();
    void this.closeCapture();
    this.set({ status: 'idle', notice: null });
  }

  private async closeCapture(): Promise<void> {
    const cap = this.capture;
    this.capture = null;
    if (cap) {
      try {
        await cap.close();
      } catch {
        /* ignore */
      }
    }
  }

  private onDeviceEnded(): void {
    if (this.state.status === 'listening' || this.state.status === 'paused') {
      this.set({ notice: 'The microphone was disconnected.' });
    }
  }

  private onMicChunk(chunk: Float32Array): void {
    if (this.state.status !== 'listening' || !this.sessionId) return;
    const engine = asrService.engine;
    if (!engine) return;
    const n = chunk.length;
    // Keep a private copy for playback / refinement / replay; the original is transferred to the worker.
    this.chunks.push(chunk.slice());
    this.totalSamples += n;

    const pk = peak(chunk);
    // Raw mic delivered ~2 s of near-silence: retry with the browser's own processing (AGC etc.), like upstream.
    this.silenceHeard += n;
    this.silencePeak = Math.max(this.silencePeak * Math.exp(-n / 16000), pk);
    if (this.silenceHeard >= 2 * 16000 && this.silencePeak < 0.001 && !this.silenceNoticeGiven) {
      if (this.rawMic) {
        this.rawMic = false;
        this.silenceHeard = 0;
        this.silencePeak = 0;
        void this.reopenMic(false);
      } else {
        this.silenceNoticeGiven = true;
        const label = this.capture?.trackLabel ?? 'default microphone';
        this.set({ notice: `No sound from the microphone "${label}". It may be muted, or not the input you speak into.` });
      }
    }

    engine.livePush(this.sessionId, chunk);

    this.levelsRing.push(pk);
    if (this.levelsRing.length > HISTORY) this.levelsRing.shift();
    this.set({
      elapsedSamples: this.totalSamples,
      elapsedSec: this.totalSamples / 16000,
      level: Math.min(1, Math.sqrt(pk)),
      levels: this.levelsRing.slice(),
      dbfs: dbfs(chunk),
    });

    if (this.auto) this.autoStep();
  }

  private async reopenMic(raw: boolean): Promise<void> {
    await this.closeCapture();
    if (this.state.status !== 'listening') return;
    try {
      const cap = await MicCapture.open({
        raw,
        onChunk: (c) => this.onMicChunk(c),
        onEnded: () => this.onDeviceEnded(),
      });
      if (this.state.status !== 'listening') {
        await cap.close();
        return;
      }
      this.capture = cap;
      if (raw) {
        this.rawMic = true;
        this.silenceHeard = 0;
        this.silencePeak = 0;
      }
    } catch (err) {
      this.set({ notice: 'Microphone: ' + errMessage(err) });
    }
  }

  private applyEvents(events: Parameters<typeof applyLiveEvents>[1], reset: boolean): void {
    this.liveWords = applyLiveEvents(this.liveWords, events, reset);
    this.set({ paras: this.liveWords.paras, open: this.liveWords.open, tail: this.liveWords.tail });
  }

  private onEvents(sid: string, events: Parameters<typeof applyLiveEvents>[1]): void {
    if (sid !== this.sessionId) return;
    this.applyEvents(events, false);
  }

  private onFinalEvents(sid: string, events: Parameters<typeof applyLiveEvents>[1]): void {
    if (sid !== this.sessionId) return;
    this.applyEvents(events, false);
  }

  // ---- auto language detection (tinylid) ------------------------------------------------------------------------

  private autoStep(): void {
    if (this.lidTask || this.lidStep >= LID_AT.length) return;
    const step = this.lidStep;
    const [sec, minP] = LID_AT[step];
    if (this.totalSamples < sec * 16000) return;
    const runId = this.runId;
    this.lidTask = (async () => {
      try {
        const lid = asrService.lid;
        if (!lid || this.state.status !== 'listening') return;
        const x = concatPcm(this.chunks);
        const sp = speechOnly(x);
        if (sp.length < sec * 16000) return; // not enough speech yet: keep the step
        const clip = sp.subarray(0, Math.min(sp.length, Math.floor(Math.max(sec, 1) * 16000)));
        const probs = await asrService.probsFor(lid, clip);
        if (!probs || runId !== this.runId || this.state.status !== 'listening') return;
        this.lidStep = step + 1;
        const ranked = rankClassProbs(lid, probs, this.cands.codes);
        if (!ranked.length) return;
        const top = ranked[0];
        const sure = top.p >= minP;
        this.set({ lid: { top: ranked.slice(0, 5), sec, minP, sure } });
        if (!sure) return;
        if (top.lang === this.currentLang) {
          this.lidConfirmed = true;
          saveLastLang(top.lang);
          this.set({ notice: `Listening… ${top.lang} (detected, ${Math.round(top.p * 100)}%)` });
          return;
        }
        if (this.lidConfirmed && top.p < 0.8) return; // a confirmed language moves only on a clearly surer answer
        await this.switchTo(top.lang, top.p, true, runId);
      } catch (err) {
        console.warn('[live] language check failed:', err);
      }
    })().finally(() => {
      if (runId === this.runId) this.lidTask = null;
    });
  }

  private async switchTo(lang: string, p: number, sure: boolean, runId: number): Promise<boolean> {
    const engine = asrService.engine;
    const settings = this.settings;
    if (!engine || !settings || runId !== this.runId) return false;
    const hit = modelForLanguage(lang);
    if (!hit) return false;
    const pct = Math.round(p * 100);
    const live = this.state.status === 'listening' || this.state.status === 'paused';
    this.set({ notice: `Listening… switching to ${lang} (${pct}%)${engine.loaded.has(hit.model.id) ? '' : ', loading its model'}` });
    try {
      await asrService.ensureModel(hit.model.id, settings, (pr) => this.set({ notice: this.installNotice(pr) }), this.abort?.signal);
    } catch (err) {
      if (runId === this.runId) this.set({ notice: `Could not switch to ${lang}: ${errMessage(err)}` });
      return false;
    }
    if (runId !== this.runId) return false;
    const sid = uid('live');
    this.sessionId = sid;
    this.liveWords = { paras: [], open: [], tail: [] };
    engine.bindLiveSession(sid, { onEvents: (e) => this.onEvents(sid, e), onFinal: (e) => this.onFinalEvents(sid, e) });
    try {
      const events = await engine.liveStart({
        sessionId: sid,
        modelId: hit.model.id,
        lang: hit.lang,
        beam: QUALITY_BEAM.fast,
        lowCpu: true,
        hints: this.state.hints || undefined,
        replay: this.chunks,
      });
      if (runId !== this.runId) return false;
      this.currentLang = hit.lang;
      this.currentModelId = hit.model.id;
      this.lidConfirmed = sure;
      saveLastLang(hit.lang);
      this.applyEvents(events, true);
      this.set({
        language: hit.lang,
        modelId: hit.model.id,
        notice: `${live ? 'Listening' : 'Done'}… ${hit.lang} (${sure ? 'detected' : 'likeliest, not sure'}, ${pct}%)`,
      });
      return true;
    } catch (err) {
      if (runId === this.runId) this.set({ notice: `Could not switch to ${lang}: ${errMessage(err)}` });
      return false;
    }
  }

  private async finalCheck(runId: number): Promise<void> {
    const lid = asrService.lid;
    if (!lid) return;
    const x = concatPcm(this.chunks);
    const sp = speechOnly(x);
    const sec = sp.length / 16000;
    if (sec < 0.5 || sec > 30) return;
    const probs = await asrService.probsFor(lid, sp.slice(0, Math.min(sp.length, 30 * 16000)));
    if (!probs) return;
    const ranked = rankClassProbs(lid, probs, this.cands.codes);
    if (!ranked.length) return;
    const top = ranked[0];
    const sure = top.p >= 0.6;
    this.set({ lid: { top: ranked.slice(0, 5), sec, minP: 0.6, sure } });
    if (sure) {
      if (top.lang !== this.currentLang) await this.switchTo(top.lang, top.p, true, runId);
      return;
    }
    if (top.p >= LID_MOVE && top.lang !== this.currentLang) await this.switchTo(top.lang, top.p, false, runId);
  }

  // ---- transport controls ---------------------------------------------------------------------------------------

  async pause(): Promise<void> {
    if (this.state.status !== 'listening') return;
    await this.capture?.pause();
    this.set({ status: 'paused', level: 0 });
  }

  async resume(): Promise<void> {
    if (this.state.status !== 'paused') return;
    await this.capture?.resume();
    this.set({ status: 'listening' });
  }

  stop(): Promise<LiveResult | null> {
    if (this.stopPromise) return this.stopPromise;
    if (this.state.status !== 'listening' && this.state.status !== 'paused') return Promise.resolve(null);
    this.stopPromise = this.doStop().finally(() => {
      this.stopPromise = null;
    });
    return this.stopPromise;
  }

  private async doStop(): Promise<LiveResult | null> {
    const runId = this.runId;
    const engine = asrService.engine;
    const settings = this.settings;
    this.set({ status: 'stopping', notice: null, level: 0 });
    await this.closeCapture();
    if (this.lidTask) {
      try {
        await this.lidTask;
      } catch {
        /* ignore */
      }
    }
    if (!engine || !settings || runId !== this.runId || !this.sessionId) {
      // runId changed: the recording was discarded while stopping/refining — stay idle instead of reporting an error.
      if (runId !== this.runId) return null;
      this.set({ status: 'error', error: 'The recognition session ended unexpectedly.' });
      return null;
    }

    // Final language verdict on the whole recording (short recordings only; longer ones were decided while recording).
    if (this.auto && !this.lidConfirmed && this.chunks.length) {
      try {
        await this.finalCheck(runId);
      } catch (err) {
        console.warn('[live] final language check failed:', err);
      }
    }
    if (runId !== this.runId || !this.sessionId) return null;

    const sid = this.sessionId;
    this.set({ finalizing: true });
    await engine.liveFinish(sid);
    if (runId !== this.runId) return null; // discarded while finishing
    const words = flattenLiveWords(this.liveWords, true);
    const initialSegments = segmentsFromWords(words);
    const totalSamples = this.totalSamples;
    const duration = totalSamples / 16000;
    const modelId = this.currentModelId;
    const lang = this.currentLang;

    let segments = initialSegments;
    let refined: { changed: number; ms: number } | null = null;
    let rtf = 0;
    let inferenceMs = 0;
    if (settings.liveRefine && duration >= 1.5 && words.length > 0) {
      this.set({ status: 'refining', refining: true, finalizing: true });
      try {
        const t0 = performance.now();
        const res = await asrService.refinePcm(this.chunks, totalSamples, modelId, lang, this.state.hints || undefined);
        const merged = refineSegments(initialSegments, res.segments);
        segments = merged.segments;
        refined = { changed: merged.changed, ms: performance.now() - t0 };
        rtf = res.rtf;
        inferenceMs = res.inferenceMs;
      } catch (err) {
        if (runId === this.runId) this.set({ notice: 'Second-pass refinement could not finish: ' + errMessage(err) });
      }
    }
    if (runId !== this.runId) return null; // discarded while refining
    const wav = encodeWavPcm16(this.chunks, 16000);
    const originalSegments = initialSegments.map((s) => ({ ...s }));
    const result: LiveResult = {
      segments,
      originalSegments,
      language: {
        mode: this.auto ? 'auto' : 'manual',
        code: lang,
        ...(this.auto ? { detected: lang, confidence: this.state.lid?.top[0]?.p } : {}),
        asr: lang,
      },
      modelId,
      quality: 'balanced',
      hints: this.state.hints,
      chunks: this.chunks,
      totalSamples,
      duration,
      rtf,
      inferenceMs,
      refined,
      wav,
    };
    this.result = result;
    this.set({
      status: 'done',
      refining: false,
      finalizing: false,
      rtf,
      refined,
      paras: this.liveWords.paras,
      open: [],
      tail: [],
    });
    return result;
  }

  /** Abort a running recording and throw the audio away. */
  async discard(): Promise<void> {
    if (this.state.status === 'idle' || this.state.status === 'done' || this.state.status === 'error') {
      this.reset();
      return;
    }
    this.runId++;
    this.abort?.abort();
    await this.closeCapture();
    if (this.sessionId) asrService.engine?.liveCancel(this.sessionId);
    this.sessionId = null;
    // Discard can be confirmed in any active state (starting / listening / paused / stopping / refining);
    // reset() refuses to run while a recording is in progress, so clear the controller directly.
    this.runId++;
    this.resetInternal();
    this.set(initialState());
  }

  /** Clear the controller back to idle (after the result has been saved as a project). */
  reset(): void {
    if (this.state.status === 'listening' || this.state.status === 'paused' || this.state.status === 'starting' || this.state.status === 'stopping' || this.state.status === 'refining') return;
    this.runId++;
    this.resetInternal();
    this.set(initialState());
  }

  private resetInternal(): void {
    this.chunks = [];
    this.totalSamples = 0;
    this.liveWords = { paras: [], open: [], tail: [] };
    this.sessionId = null;
    this.settings = null;
    this.abort = null;
    this.cands = { ids: [], codes: [], candidatesCsv: '' };
    this.currentLang = '';
    this.currentModelId = '';
    this.rawMic = true;
    this.silenceHeard = 0;
    this.silencePeak = 0;
    this.silenceNoticeGiven = false;
    this.lidConfirmed = false;
    this.lidStep = 0;
    this.lidTask = null;
    this.levelsRing = [];
    this.result = null;
  }

  /** Replace state wholesale; only used internally through set(). */
  private setState(s: LiveState): void {
    this.state = s;
    for (const cb of this.subs) cb();
  }
}

export const liveController = new LiveController();
