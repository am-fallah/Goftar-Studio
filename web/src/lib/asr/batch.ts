// Batch (file) transcription controller: a sequential job queue over the shared ASR engine.
//
// Long-form safety: audio is decoded in bounded windows, PCM is pushed to the worker in 5 s chunks with
// back-pressure, partial progress is checkpointed to a draft project in IndexedDB every few seconds, and
// cancellation takes effect within one chunk. Jobs are NOT resumable after a reload: a job that was running when the
// tab closed leaves an "interrupted" project with whatever was transcribed so far, and the user can drop the file
// again. Nothing here pretends otherwise.

import { asrService, type RunFileResult } from './service';
import type { AsrWord } from '../engine/protocol';
import type { ProbeResult } from '../audio/ffmpeg';
import { decodeMedia, probeMediaFile, type DecodedAudio } from '../audio/decode';
import { segmentsFromWords } from '../text/segment';
import { getSettings } from '../settings';
import { deleteProject, mediaKeyFor, putProject, saveMediaToOpfs } from '../projects/store';
import { modelById } from '../models/catalog';
import type { InstallProgress } from '../models/store';
import type { Project, QualityMode } from '../types';
import { formatBytes, uid } from '../util';

export type JobStatus = 'queued' | 'running' | 'done' | 'error' | 'cancelled';

export type JobStage = 'queued' | 'decoding' | 'probing' | 'extracting' | 'detecting' | 'model' | 'transcribing' | 'saving' | 'done';

export interface JobOptions {
  languageMode: 'auto' | 'manual';
  manualLang?: string;
  quality: QualityMode;
  hints: string;
  forceFallback?: boolean;
  streamIndex?: number;
  saveMedia?: boolean;
}

export interface BatchJob {
  id: string;
  projectId: string;
  file: File;
  name: string;
  size: number;
  mime: string;
  status: JobStatus;
  stage: JobStage;
  detail: string;
  /** Overall progress 0..1 (includes decode, detection, model install and transcription) */
  progress: number;
  /** Decode/extract progress 0..1 while that stage is active */
  decodeProgress?: number;
  /** Seconds of audio processed by the recogniser so far (long-form checkpointing) */
  position: number;
  duration: number;
  /** Real-time factor observed so far (inference seconds per audio second) */
  rtf: number;
  etaSec: number | null;
  startedAt: number | null;
  finishedAt: number | null;
  error: string | null;
  warnings: string[];
  options: JobOptions;
  project: Project | null;
  /** Set while a model pack is being downloaded for this job */
  modelProgress: InstallProgress | null;
  addedAt: number;
}

/** Scratch storage for a queued job: probe results and already-decoded PCM (dropped when the job finishes). */
const scratch = new Map<string, { probe?: ProbeResult; decoded?: DecodedAudio }>();

class BatchController {
  private jobList: BatchJob[] = [];
  private subs = new Set<() => void>();
  private running = false;
  private currentAbort: AbortController | null = null;
  private currentId: string | null = null;
  private snapshot: BatchJob[] = [];

  subscribe = (cb: () => void): (() => void) => {
    this.subs.add(cb);
    return () => this.subs.delete(cb);
  };

  getJobs = (): BatchJob[] => this.snapshot;

  private emit(): void {
    this.snapshot = this.jobList.slice();
    for (const cb of this.subs) cb();
  }

  private update(id: string, patch: Partial<BatchJob>): void {
    const i = this.jobList.findIndex((j) => j.id === id);
    if (i < 0) return;
    this.jobList[i] = { ...this.jobList[i], ...patch };
    this.emit();
  }

  get(id: string): BatchJob | undefined {
    return this.jobList.find((j) => j.id === id);
  }

  isRunning(): boolean {
    return this.running;
  }

  currentJobId(): string | null {
    return this.currentId;
  }

  /** Add files to the queue. Defaults come from settings; `override` lets the UI pass explicit choices. */
  add(files: File[], override: Partial<JobOptions> = {}): BatchJob[] {
    const s = getSettings();
    const added: BatchJob[] = [];
    for (const file of files) {
      const opts: JobOptions = {
        languageMode: override.languageMode ?? (s.autoDetectLanguage ? 'auto' : 'manual'),
        manualLang: override.manualLang,
        quality: override.quality ?? s.quality,
        hints: override.hints ?? '',
        forceFallback: override.forceFallback,
        streamIndex: override.streamIndex,
        saveMedia: override.saveMedia,
      };
      const id = uid('job');
      const job: BatchJob = {
        id,
        projectId: uid('prj'),
        file,
        name: file.name || 'audio',
        size: file.size,
        mime: file.type || '',
        status: 'queued',
        stage: 'queued',
        detail: '',
        progress: 0,
        position: 0,
        duration: 0,
        rtf: 0,
        etaSec: null,
        startedAt: null,
        finishedAt: null,
        error: null,
        warnings: [],
        options: opts,
        project: null,
        modelProgress: null,
        addedAt: Date.now(),
      };
      this.jobList.push(job);
      added.push(job);
    }
    this.emit();
    void this.pump();
    return added;
  }

  /** Probe a media file for audio tracks (loads the FFmpeg fallback core on first use). */
  async probe(file: File): Promise<ProbeResult> {
    return probeMediaFile(file, file.name);
  }

  setOptions(id: string, patch: Partial<JobOptions>): void {
    const job = this.get(id);
    if (!job || job.status === 'running' || job.status === 'done') return;
    this.update(id, { options: { ...job.options, ...patch } });
  }

  cancel(id: string): void {
    const job = this.get(id);
    if (!job) return;
    if (job.status === 'running' && this.currentId === id) {
      this.currentAbort?.abort();
      return;
    }
    if (job.status === 'queued') {
      this.jobList = this.jobList.filter((j) => j.id !== id);
      scratch.delete(id);
      this.emit();
    }
  }

  cancelAll(): void {
    this.jobList = this.jobList.filter((j) => {
      if (j.status === 'queued') {
        scratch.delete(j.id);
        return false;
      }
      if (j.status === 'running') this.currentAbort?.abort();
      return true;
    });
    this.emit();
  }

  /** Remove a finished/failed/cancelled job row (the saved project stays in Projects). */
  remove(id: string): void {
    const job = this.get(id);
    if (!job || job.status === 'running' || job.status === 'queued') return;
    this.jobList = this.jobList.filter((j) => j.id !== id);
    scratch.delete(id);
    this.emit();
  }

  clearFinished(): void {
    this.jobList = this.jobList.filter((j) => j.status === 'running' || j.status === 'queued');
    this.emit();
  }

  /** Re-queue a failed or cancelled job. Partial results of the previous attempt are discarded. */
  retry(id: string): void {
    const job = this.get(id);
    if (!job || (job.status !== 'error' && job.status !== 'cancelled')) return;
    if (job.project && job.project.segments.length) void deleteProject(job.project.id).catch(() => undefined);
    scratch.delete(id);
    this.update(id, {
      status: 'queued',
      stage: 'queued',
      detail: '',
      progress: 0,
      decodeProgress: undefined,
      position: 0,
      rtf: 0,
      etaSec: null,
      startedAt: null,
      finishedAt: null,
      error: null,
      warnings: [],
      project: null,
      modelProgress: null,
      projectId: uid('prj'),
    });
    void this.pump();
  }

  private async pump(): Promise<void> {
    if (this.running) return;
    this.running = true;
    try {
      for (;;) {
        const next = this.jobList.find((j) => j.status === 'queued');
        if (!next) break;
        await this.runJob(next.id);
      }
    } finally {
      this.running = false;
      this.currentId = null;
      this.currentAbort = null;
      this.emit();
    }
  }

  private async runJob(jobId: string): Promise<void> {
    const job = this.get(jobId);
    if (!job || job.status !== 'queued') return;
    const settings = getSettings();
    const abort = new AbortController();
    this.currentAbort = abort;
    this.currentId = jobId;
    const startedAt = Date.now();
    const opts = job.options;
    this.update(jobId, {
      status: 'running',
      stage: 'decoding',
      detail: '',
      startedAt,
      error: null,
      warnings: [],
      modelProgress: null,
    });

    let pieces: AsrWord[][] = [];
    let duration = 0;
    let lastCheckpoint = 0;
    let checkpointing = false;
    // What is known about the run so far. Checkpoint drafts and partial transcripts (cancel / failure) reuse it so a
    // partial project still records the decoded container, the model that produced the words and the language.
    let decodedMeta: { duration: number; container?: string; usedFallback?: boolean } | null = null;
    let modelIdUsed = '';
    const partialLangCode = (): string => {
      if (opts.languageMode === 'manual') return opts.manualLang ?? '';
      const m = modelIdUsed ? modelById(modelIdUsed) : undefined;
      // A single-language pack (e.g. `fa`, `de`, `ja`) identifies the language; multi-language packs stay unknown
      // until the full run reports its detection result.
      return m && m.langs.length === 1 ? m.langs[0].code : '';
    };

    const baseProject = (status: Project['status'], fields: Partial<Project>): Project => {
      const prev = job.project;
      return {
        schema: 1,
        id: job.projectId,
        name: stripExt(job.name),
        createdAt: startedAt,
        updatedAt: Date.now(),
        status,
        source: {
          kind: kindOf(job),
          name: job.name,
          mimeType: job.mime,
          size: job.size,
          duration: duration || decodedMeta?.duration || 0,
          persisted: false,
          mediaKey: prev?.source.mediaKey,
          container: prev?.source.container ?? decodedMeta?.container,
          usedFallback: prev?.source.usedFallback ?? decodedMeta?.usedFallback,
        },
        language: { mode: opts.languageMode, code: prev?.language.code || partialLangCode() || opts.manualLang || '' },
        config: { modelId: prev?.config.modelId || modelIdUsed, quality: opts.quality, hints: opts.hints },
        segments: [],
        originalSegments: [],
        transcribed: false,
        refined: false,
        cues: null,
        cueSettings: { ...settings.cue },
        offset: 0,
        ...fields,
      };
    };

    /** Persist words recognized so far as a draft project (throttled; never touches the worker). */
    const checkpoint = async (): Promise<void> => {
      if (checkpointing || abort.signal.aborted) return;
      if (!pieces.length) return;
      const segs = segmentsFromWords(pieces.flat());
      if (!segs.length) return;
      checkpointing = true;
      try {
        await putProject(baseProject('transcribing', { segments: segs }));
      } catch (err) {
        console.warn('[batch] checkpoint failed:', err);
      } finally {
        checkpointing = false;
      }
    };

    try {
      // ---- decode (with progress) ----
      const pre = scratch.get(jobId) ?? {};
      let decoded = pre.decoded;
      const decodeCtl = new AbortController();
      const onOuterAbort = () => decodeCtl.abort();
      abort.signal.addEventListener('abort', onOuterAbort, { once: true });
      try {
        if (!decoded) {
          decoded = await decodeMedia(job.file, job.name, {
            forceFallback: opts.forceFallback,
            streamIndex: opts.streamIndex,
            probe: pre.probe,
            signal: decodeCtl.signal,
            onStage: (st, detail) => {
              if (st === 'reading' || st === 'native') this.update(jobId, { stage: 'decoding', detail: '' });
              else if (st === 'probing') this.update(jobId, { stage: 'probing', detail: 'Reading the container with FFmpeg' });
              else if (st === 'extracting') this.update(jobId, { stage: 'extracting', detail: detail ? `Extracting ${detail}` : 'Extracting audio' });
            },
            onProgress: (f) => this.update(jobId, { progress: 0.02 + 0.18 * Math.min(1, Math.max(0, f)), decodeProgress: f }),
          });
          scratch.set(jobId, { ...pre, decoded });
        }
      } finally {
        abort.signal.removeEventListener('abort', onOuterAbort);
      }
      if (abort.signal.aborted) throw new DOMException('Transcription cancelled', 'AbortError');
      duration = decoded.duration;
      decodedMeta = { duration: decoded.duration, container: decoded.container, usedFallback: decoded.usedFallback };
      this.update(jobId, { duration, stage: 'detecting', detail: '', progress: Math.max(0.2, this.get(jobId)?.progress ?? 0.2), decodeProgress: undefined });

      // ---- run the ASR pipeline over the decoded PCM (no second decode) ----
      const res: RunFileResult = await asrService.runFile({
        file: job.file,
        name: job.name,
        settings,
        languageMode: opts.languageMode,
        manualLang: opts.manualLang,
        quality: opts.quality,
        hints: opts.hints,
        signal: abort.signal,
        predecoded: {
          chunks: decoded.chunks,
          totalSamples: decoded.totalSamples,
          meta: {
            totalSamples: decoded.totalSamples,
            duration: decoded.duration,
            usedFallback: decoded.usedFallback,
            container: decoded.container,
            streams: decoded.streams,
            streamIndex: decoded.streamIndex,
          },
        },
        releaseChunks: false,
        onStage: (stageName, detail) => {
          if (stageName === 'detecting') this.update(jobId, { stage: 'detecting', detail: detail ?? '' });
          else if (stageName === 'model') {
            modelIdUsed = detail ?? '';
            const m = modelById(detail);
            this.update(jobId, { stage: 'model', detail: m ? m.nameEn : (detail ?? '') });
          } else if (stageName === 'transcribing') this.update(jobId, { stage: 'transcribing', detail: '' });
        },
        onModelProgress: (mp) => {
          let frac = 0;
          if (mp.phase === 'download') frac = mp.total > 0 ? (mp.loaded / mp.total) * 0.85 : 0;
          else if (mp.phase === 'decompress' || mp.phase === 'verify') frac = 0.9;
          else if (mp.phase === 'store' || mp.phase === 'done') frac = 1;
          this.update(jobId, {
            modelProgress: mp,
            progress: 0.22 + 0.08 * frac,
            detail:
              mp.phase === 'download'
                ? `${formatBytes(mp.loaded)} / ${formatBytes(mp.total)} — ${mp.sourceLabel}`
                : mp.phase === 'done'
                  ? 'Installed'
                  : 'Verifying and storing',
          });
        },
        // Accumulate streamed word pieces as chunks finish, so checkpoints and cancellation keep partial results.
        onPieces: (p) => {
          pieces.push(...p);
        },
        onTranscribeProgress: (meta) => {
          const progress = Math.min(1, Math.max(0, meta.progress));
          const rtf = meta.rtf || 0;
          const remaining = Math.max(0, decoded!.duration - meta.position);
          const etaSec = meta.position > 0.2 && rtf > 0 ? remaining * rtf : null;
          this.update(jobId, { stage: 'transcribing', progress: 0.3 + 0.68 * progress, position: meta.position, rtf, etaSec });
          const now = Date.now();
          if (now - lastCheckpoint > 5000) {
            lastCheckpoint = now;
            void checkpoint();
          }
        },
      });
      if (abort.signal.aborted) throw new DOMException('Transcription cancelled', 'AbortError');
      pieces = res.pieces;

      // ---- persist the project (and optionally its media) ----
      this.update(jobId, { stage: 'saving', progress: 0.99, detail: '', etaSec: null });
      // Let an in-flight checkpoint finish so it cannot overwrite the finished project afterwards.
      while (checkpointing) await new Promise((r) => setTimeout(r, 20));
      let project = baseProject('ready', {
        name: stripExt(job.name),
        source: {
          kind: kindOf(job),
          name: job.name,
          mimeType: job.mime,
          size: job.size,
          duration: res.decoded.duration,
          persisted: false,
          container: res.decoded.container,
          usedFallback: res.decoded.usedFallback,
        },
        language: {
          mode: res.languageMode,
          code: res.lang,
          ...(res.detected ? { detected: res.detected } : {}),
          ...(res.confidence !== undefined ? { confidence: res.confidence } : {}),
          asr: res.asrLang,
        },
        config: { modelId: res.modelId, quality: opts.quality, hints: opts.hints },
        segments: res.segments,
        originalSegments: res.segments.map((s) => ({ ...s, id: uid('seg') })),
        transcribed: true,
        stats: {
          words: res.segments.reduce((n, s) => n + s.words.length, 0),
          duration: res.decoded.duration,
          rtf: res.rtf,
          inferenceMs: res.inferenceMs,
        },
      });
      const warnings: string[] = [];
      const saveMedia = opts.saveMedia ?? settings.keepSourceMedia;
      const maxBytes = Math.max(1, settings.keepMediaMaxMb) * 1024 * 1024;
      if (saveMedia && job.size <= maxBytes) {
        const key = mediaKeyFor(job.projectId, job.name);
        const saved = await saveMediaToOpfs(key, job.file);
        if (saved.persisted) {
          project.source.persisted = true;
          project.source.mediaKey = saved.mediaKey;
        } else if (saved.error) {
          warnings.push(`Source media was not stored for playback: ${saved.error}`);
        }
      } else if (saveMedia && job.size > maxBytes) {
        warnings.push(`Source media (${formatBytes(job.size)}) is larger than the ${settings.keepMediaMaxMb} MB playback limit and was not stored.`);
      }
      await putProject(project);
      scratch.delete(jobId);
      job.project = project;
      this.update(jobId, {
        status: 'done',
        stage: 'done',
        progress: 1,
        position: duration,
        duration,
        rtf: res.rtf,
        etaSec: 0,
        finishedAt: Date.now(),
        project,
        warnings,
        modelProgress: null,
        detail: '',
      });
    } catch (err) {
      const aborted = abort.signal.aborted || (err instanceof DOMException && err.name === 'AbortError');
      const words = pieces.flat();
      let partial: Project | null = null;
      if (words.length) {
        try {
          const segs = segmentsFromWords(words);
          partial = baseProject('ready', {
            segments: segs,
            originalSegments: segs.map((s) => ({ ...s, id: uid('seg') })),
            transcribed: true,
            stats: {
              words: segs.reduce((n, s) => n + s.words.length, 0),
              duration: decodedMeta?.duration ?? duration,
            },
            notes: aborted
              ? 'Partial transcript: transcription was cancelled before the end of the file.'
              : 'Partial transcript: transcription failed before the end of the file.',
            ...(aborted ? {} : { error: errMsg(err) }),
          });
          while (checkpointing) await new Promise((r) => setTimeout(r, 20));
          await putProject(partial);
        } catch (saveErr) {
          console.warn('[batch] could not save partial project:', saveErr);
          partial = null;
        }
      }
      scratch.delete(jobId);
      if (aborted) {
        this.update(jobId, {
          status: 'cancelled',
          stage: 'queued',
          detail: partial ? 'Cancelled — partial transcript saved to Projects' : 'Cancelled',
          finishedAt: Date.now(),
          etaSec: null,
          project: partial,
          modelProgress: null,
        });
      } else {
        this.update(jobId, { status: 'error', error: errMsg(err), detail: '', finishedAt: Date.now(), etaSec: null, project: partial, modelProgress: null });
      }
    }
  }
}

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function stripExt(name: string): string {
  const i = name.lastIndexOf('.');
  return (i > 0 ? name.slice(0, i) : name) || 'Transcript';
}

function kindOf(job: Pick<BatchJob, 'mime' | 'name'>): Project['source']['kind'] {
  const mime = job.mime.toLowerCase();
  if (mime.startsWith('video/')) return 'video';
  const ext = job.name.toLowerCase().split('.').pop() ?? '';
  if (['mp4', 'mov', 'mkv', 'webm', 'avi', 'm4v', 'mpeg', 'mpg', 'ts', 'mts', 'm2ts', 'flv', 'wmv', '3gp', 'ogv'].includes(ext)) return 'video';
  return 'audio';
}

export const MEDIA_EXTS = new Set([
  'wav', 'mp3', 'm4a', 'aac', 'flac', 'ogg', 'oga', 'opus', 'aiff', 'aif', 'caf', 'wma', 'amr', 'wv',
  'mp4', 'm4v', 'mov', 'mkv', 'webm', 'avi', 'mpeg', 'mpg', 'ts', 'mts', 'm2ts', 'vob', 'flv', 'wmv', '3gp', 'ogv', 'mxf', 'asf',
]);

/** Best-effort check for obviously unsupported (non-media) files before queueing. */
export function looksLikeMedia(file: File): boolean {
  const mime = (file.type || '').toLowerCase();
  if (mime.startsWith('audio/') || mime.startsWith('video/')) return true;
  const ext = (file.name.toLowerCase().split('.').pop() ?? '').trim();
  return ext ? MEDIA_EXTS.has(ext) : false;
}

export const batchController = new BatchController();
