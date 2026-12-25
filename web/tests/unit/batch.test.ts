// Unit tests for the batch (file) transcription controller: job lifecycle and stage transitions, streaming
// checkpoints, cancellation with partial results, retry cleanup, queue management and media classification.
// The ASR service and the decoder are replaced by controllable fakes; project persistence uses the REAL store
// (IndexedDB via fake-indexeddb) so the test also proves that checkpoints and partial projects are saved.

import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const mocks = vi.hoisted(() => ({
  runFile: vi.fn(),
  decodeMedia: vi.fn(),
  probeMediaFile: vi.fn(),
}));

vi.mock('../../src/lib/asr/service', () => ({ asrService: { runFile: mocks.runFile } }));
vi.mock('../../src/lib/audio/decode', () => ({ decodeMedia: mocks.decodeMedia, probeMediaFile: mocks.probeMediaFile }));

import { batchController, looksLikeMedia } from '../../src/lib/asr/batch';
import type { RunFileOptions, RunFileResult } from '../../src/lib/asr/service';
import type { DecodeOptions, DecodedAudio } from '../../src/lib/audio/decode';
import type { AsrWord } from '../../src/lib/engine/protocol';
import type { InstallProgress } from '../../src/lib/models/store';
import { deleteAllProjects, getProject, listProjectSummaries } from '../../src/lib/projects/store';
import { segmentsFromWords } from '../../src/lib/text/segment';

const w = (text: string, start: number, end: number): AsrWord => ({ text, start, end });

function decoded(duration = 5, patch: Partial<DecodedAudio> = {}): DecodedAudio {
  const totalSamples = Math.round(duration * 16_000);
  return { chunks: [new Float32Array(totalSamples)], totalSamples, duration, usedFallback: false, container: 'PCM', streams: [], streamIndex: 0, ...patch };
}

/** Decoder fake: reports progress and resolves with `audio`. */
function okDecode(audio: DecodedAudio = decoded()) {
  return async (_file: Blob, _name: string, opts: DecodeOptions = {}): Promise<DecodedAudio> => {
    opts.onStage?.('reading');
    opts.onProgress?.(0.4);
    opts.onStage?.('extracting', 'audio');
    opts.onProgress?.(1);
    return audio;
  };
}

/** ASR service fake: streams each piece group and reports progress, then resolves like the real pipeline. */
function okRun(pieces: AsrWord[][], extra: Partial<RunFileResult> = {}) {
  return async (opts: RunFileOptions): Promise<RunFileResult> => {
    opts.onStage?.('detecting', '');
    opts.onStage?.('model', 'fa');
    opts.onModelProgress?.({ modelId: 'fa', phase: 'download', loaded: 50, total: 100, sourceLabel: 'bundled preview copy', attempt: 1 } satisfies InstallProgress);
    opts.onModelProgress?.({ modelId: 'fa', phase: 'done', loaded: 100, total: 100, sourceLabel: 'bundled preview copy', attempt: 1 } satisfies InstallProgress);
    opts.onStage?.('transcribing');
    const meta = opts.predecoded!.meta!;
    const duration = meta.duration;
    let done = 0;
    for (const p of pieces) {
      done++;
      opts.onPieces?.([p]);
      opts.onTranscribeProgress?.({ position: Math.min(duration, (duration * done) / pieces.length), progress: done / pieces.length, rtf: 0.15 });
    }
    return {
      decoded: meta,
      modelId: 'fa',
      lang: opts.manualLang ?? 'fa',
      languageMode: opts.languageMode,
      detected: 'fa',
      confidence: 0.9,
      asrLang: 'fa',
      pieces,
      segments: segmentsFromWords(pieces.flat()),
      rtf: 0.15,
      inferenceMs: 750,
      ...extra,
    };
  };
}

/** A runFile fake that streams one piece, then hangs until the job's signal is aborted. */
function pausingRun(streamed: AsrWord[][] = []): (opts: RunFileOptions) => Promise<RunFileResult> {
  return (opts: RunFileOptions) =>
    new Promise<RunFileResult>((_resolve, reject) => {
      opts.onStage?.('transcribing');
      for (const p of streamed) {
        opts.onPieces?.([p]);
        opts.onTranscribeProgress?.({ position: 5, progress: 0.5, rtf: 0.3 });
      }
      if (opts.signal?.aborted) {
        reject(new DOMException('cancelled', 'AbortError'));
        return;
      }
      opts.signal?.addEventListener('abort', () => reject(new DOMException('cancelled', 'AbortError')), { once: true });
    });
}

const tick = (): Promise<void> => new Promise((r) => setTimeout(r, 5));

async function waitFor<T>(label: string, fn: () => T | Promise<T>, timeoutMs = 3000): Promise<T> {
  const start = Date.now();
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() - start > timeoutMs) throw new Error(`timed out waiting for: ${label}`);
    await tick();
  }
}

function addJob(name: string, patch: Partial<{ languageMode: 'auto' | 'manual'; manualLang: string; quality: 'fast' | 'balanced' | 'accurate'; hints: string; saveMedia: boolean }> = {}) {
  const file = new File([new Uint8Array(2048)], name, { type: name.endsWith('.wav') ? 'audio/wav' : 'audio/mpeg' });
  const [job] = batchController.add([file], { saveMedia: false, ...patch });
  return job;
}

beforeEach(async () => {
  mocks.runFile.mockReset();
  mocks.decodeMedia.mockReset();
  mocks.probeMediaFile.mockReset();
  // Stop anything left over from a previous test, then clear the queue.
  for (const j of batchController.getJobs()) {
    if (j.status === 'running') batchController.cancel(j.id);
  }
  batchController.cancelAll();
  await waitFor('controller idle', () => !batchController.isRunning() && batchController.getJobs().every((j) => j.status !== 'queued' && j.status !== 'running'));
  batchController.clearFinished();
  await deleteAllProjects();
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('batch job lifecycle', () => {
  it('runs decode → detect → model → transcribe → save and persists a ready project', async () => {
    const audio = decoded(5);
    mocks.decodeMedia.mockImplementation(okDecode(audio));
    const pieces = [[w('سلام', 0, 0.6), w('دنیا', 0.6, 1.2)], [w('پایان', 4.4, 5)]];
    mocks.runFile.mockImplementation(okRun(pieces));

    // Record every stage the job passes through, starting before it is queued.
    const seenStages: string[] = [];
    const off = batchController.subscribe(() => {
      const j = batchController.getJobs().find((x) => x.name === 'sample.wav');
      if (j && seenStages[seenStages.length - 1] !== j.stage) seenStages.push(j.stage);
    });
    const job = addJob('sample.wav');
    expect(job.name).toBe('sample.wav');
    expect(job.options).toMatchObject({ languageMode: 'auto', quality: 'balanced', hints: '', saveMedia: false });
    await waitFor('job done', () => batchController.get(job.id)?.status === 'done');
    off();

    // Stages are visited in pipeline order and none are skipped.
    expect(seenStages).toEqual(['queued', 'decoding', 'extracting', 'detecting', 'model', 'transcribing', 'saving', 'done']);
    expect(seenStages.indexOf('decoding')).toBeLessThan(seenStages.indexOf('detecting'));
    expect(seenStages.indexOf('detecting')).toBeLessThan(seenStages.indexOf('model'));
    expect(seenStages.indexOf('model')).toBeLessThan(seenStages.indexOf('transcribing'));
    expect(seenStages.indexOf('transcribing')).toBeLessThan(seenStages.indexOf('saving'));
    expect(seenStages.indexOf('saving')).toBeLessThan(seenStages.indexOf('done'));
    expect(seenStages[seenStages.length - 1]).toBe('done');

    // decodeMedia was called once with the job file; runFile reused the decoded PCM (no second decode).
    expect(mocks.decodeMedia).toHaveBeenCalledTimes(1);
    expect(mocks.decodeMedia.mock.calls[0][1]).toBe('sample.wav');
    expect(mocks.runFile).toHaveBeenCalledTimes(1);
    const runOpts = mocks.runFile.mock.calls[0][0] as RunFileOptions;
    expect(runOpts.languageMode).toBe('auto');
    expect(runOpts.quality).toBe('balanced');
    expect(runOpts.releaseChunks).toBe(false);
    expect(runOpts.predecoded?.chunks).toBe(audio.chunks); // the exact decoded chunks, not a copy
    expect(runOpts.predecoded?.totalSamples).toBe(audio.totalSamples);
    expect(runOpts.predecoded?.meta).toMatchObject({ duration: 5, usedFallback: false, container: 'PCM', streamIndex: 0 });

    const done = batchController.get(job.id)!;
    expect(done).toMatchObject({ status: 'done', stage: 'done', progress: 1, position: 5, duration: 5, rtf: 0.15, etaSec: 0, error: null, warnings: [], modelProgress: null });
    expect(done.finishedAt).toBeGreaterThanOrEqual(done.startedAt!);
    expect(done.project).not.toBeNull();

    const project = done.project!;
    expect(project).toMatchObject({
      schema: 1,
      id: job.projectId,
      name: 'sample',
      status: 'ready',
      transcribed: true,
      refined: false,
      cues: null,
      offset: 0,
      source: { kind: 'audio', name: 'sample.wav', mimeType: 'audio/wav', size: 2048, duration: 5, persisted: false, usedFallback: false, container: 'PCM' },
      language: { mode: 'auto', code: 'fa', detected: 'fa', confidence: 0.9, asr: 'fa' },
      config: { modelId: 'fa', quality: 'balanced', hints: '' },
      stats: { words: 3, duration: 5, rtf: 0.15, inferenceMs: 750 },
    });
    expect(project.segments.map((s) => s.text)).toEqual(['سلام دنیا', 'پایان']);
    expect(project.segments.every((s) => s.originalText === s.text && !s.edited)).toBe(true);
    // the untouched first-pass copy has its own segment ids
    expect(project.originalSegments.map((s) => s.text)).toEqual(['سلام دنیا', 'پایان']);
    expect(project.originalSegments[0].id).not.toBe(project.segments[0].id);

    expect(await getProject(job.projectId)).toEqual(project);
    const summaries = await listProjectSummaries();
    expect(summaries).toHaveLength(1);
    expect(summaries[0]).toMatchObject({ id: job.projectId, name: 'sample', status: 'ready', words: 3, duration: 5, language: 'fa', snippet: 'سلام دنیا' });
  });

  it('classifies video containers as video projects and keeps the source metadata', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(3, { usedFallback: true, container: 'matroska,webm' })));
    mocks.runFile.mockImplementation(okRun([[w('سلام', 0, 1)]], { lang: 'fa' }));
    const file = new File([new Uint8Array(64)], 'lecture.mkv', { type: '' });
    const [job] = batchController.add([file], { saveMedia: false, languageMode: 'manual', manualLang: 'fa', quality: 'accurate', hints: 'کلیدواژه' });
    await waitFor('job done', () => batchController.get(job.id)?.status === 'done');
    const project = batchController.get(job.id)!.project!;
    expect(project.source).toMatchObject({ kind: 'video', name: 'lecture.mkv', mimeType: '', duration: 3, usedFallback: true, container: 'matroska,webm' });
    expect(project.config).toEqual({ modelId: 'fa', quality: 'accurate', hints: 'کلیدواژه' });
    expect(project.language).toMatchObject({ mode: 'manual', code: 'fa', asr: 'fa' });
    const runOpts = mocks.runFile.mock.calls[0][0] as RunFileOptions;
    expect(runOpts).toMatchObject({ languageMode: 'manual', manualLang: 'fa', quality: 'accurate', hints: 'کلیدواژه' });
  });

  it('adds a warning (not an error) when OPFS is unavailable for playback media', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(2)));
    mocks.runFile.mockImplementation(okRun([[w('سلام', 0, 1)]]));
    const file = new File([new Uint8Array(1024)], 'clip.wav', { type: 'audio/wav' });
    const [job] = batchController.add([file], { saveMedia: true });
    await waitFor('job done', () => batchController.get(job.id)?.status === 'done');
    const done = batchController.get(job.id)!;
    expect(done.status).toBe('done');
    expect(done.warnings).toHaveLength(1);
    expect(done.warnings[0]).toMatch(/Source media was not stored for playback/);
    expect(done.project!.source.persisted).toBe(false);
    expect(done.project!.source.mediaKey).toBeUndefined();
  });
});

describe('long-form checkpoints and cancellation', () => {
  it('checkpoints partial words as a draft project while transcribing, then saves a partial ready project on cancel', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(30)));
    mocks.runFile.mockImplementation(pausingRun([[w('سلام', 0, 0.8), w('دنیا', 0.8, 1.6)]]));

    const job = addJob('long.wav');
    // Pipeline reaches transcription with the first chunk's words.
    await waitFor('transcribing with position', () => {
      const j = batchController.get(job.id);
      return j?.stage === 'transcribing' && j.position === 5 && j.progress > 0.6 ? j : null;
    });
    // The first progress report triggers a throttled checkpoint of the words so far.
    const draft = await waitFor('draft checkpoint saved', async () => {
      const p = await getProject(job.projectId);
      return p && p.status === 'transcribing' ? p : null;
    });
    if (!draft) throw new Error('unreachable: waitFor returned null');
    expect(draft.segments.map((s) => s.text)).toEqual(['سلام دنیا']);
    expect(draft.transcribed).toBe(false);
    expect(draft.language.code).toBe(''); // not known yet while transcribing
    expect((await listProjectSummaries()).find((s) => s.id === job.projectId)).toMatchObject({ status: 'transcribing', words: 2 });

    // The job row exposes ETA from the observed RTF: remaining = 30 - 5 = 25 s × 0.3 = 7.5 s
    const mid = batchController.get(job.id)!;
    expect(mid.rtf).toBe(0.3);
    expect(mid.etaSec).toBeCloseTo(7.5, 5);
    expect(mid.stage).toBe('transcribing');
    expect(mid.progress).toBeCloseTo(0.3 + 0.68 * 0.5, 6);

    batchController.cancel(job.id);
    await waitFor('cancelled', () => batchController.get(job.id)?.status === 'cancelled');
    const cancelled = batchController.get(job.id)!;
    expect(cancelled.stage).toBe('queued');
    expect(cancelled.detail).toMatch(/partial transcript saved/);
    expect(cancelled.etaSec).toBeNull();
    expect(cancelled.finishedAt).not.toBeNull();
    expect(cancelled.project).not.toBeNull();

    const partial = cancelled.project!;
    expect(partial).toMatchObject({ id: job.projectId, status: 'ready', transcribed: true, name: 'long' });
    expect(partial.segments.map((s) => s.text)).toEqual(['سلام دنیا']);
    expect(partial.originalSegments.map((s) => s.text)).toEqual(['سلام دنیا']);
    expect(partial.originalSegments[0].id).not.toBe(partial.segments[0].id);
    expect(partial.notes).toMatch(/cancelled before the end of the file/);
    expect(partial.error).toBeUndefined();
    // the partial project replaced the draft in storage; nothing is left marked "transcribing"
    expect(await getProject(job.projectId)).toEqual(partial);
    const summaries = await listProjectSummaries();
    expect(summaries).toHaveLength(1);
    expect(summaries[0]).toMatchObject({ id: job.projectId, status: 'ready', words: 2 });
  });

  it('cancelling before any words were produced leaves no project behind', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(20)));
    mocks.runFile.mockImplementation(pausingRun([]));
    const job = addJob('silent.wav');
    await waitFor('transcribing', () => batchController.get(job.id)?.stage === 'transcribing');
    batchController.cancel(job.id);
    await waitFor('cancelled', () => batchController.get(job.id)?.status === 'cancelled');
    const cancelled = batchController.get(job.id)!;
    expect(cancelled.detail).toBe('Cancelled');
    expect(cancelled.project).toBeNull();
    expect(await getProject(job.projectId)).toBeNull();
    expect(await listProjectSummaries()).toEqual([]);
  });

  it('cancelling during decode rejects before any ASR work starts', async () => {
    mocks.decodeMedia.mockImplementation(
      (_file: Blob, _name: string, opts: DecodeOptions = {}) =>
        new Promise<DecodedAudio>((_resolve, reject) => {
          opts.onStage?.('probing');
          opts.signal?.addEventListener('abort', () => reject(new DOMException('cancelled', 'AbortError')), { once: true });
        }),
    );
    const job = addJob('slow.mkv');
    await waitFor('probing', () => batchController.get(job.id)?.stage === 'probing');
    expect(batchController.get(job.id)?.detail).toMatch(/FFmpeg/);
    batchController.cancel(job.id);
    await waitFor('cancelled', () => batchController.get(job.id)?.status === 'cancelled');
    expect(mocks.runFile).not.toHaveBeenCalled();
    expect(batchController.get(job.id)?.project).toBeNull();
    expect(await getProject(job.projectId)).toBeNull();
  });

  it('keeps partial words and the error message when the worker fails mid-file', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(30)));
    mocks.runFile.mockImplementation(async (opts: RunFileOptions) => {
      opts.onStage?.('transcribing');
      opts.onPieces?.([[w('یک', 0, 0.5), w('دو', 0.5, 1)]]);
      opts.onTranscribeProgress?.({ position: 5, progress: 0.1, rtf: 0.2 });
      await new Promise((r) => setTimeout(r, 10));
      throw new Error('tinyasr_file_push failed');
    });
    const job = addJob('broken.wav');
    await waitFor('error', () => batchController.get(job.id)?.status === 'error');
    const failed = batchController.get(job.id)!;
    expect(failed.error).toBe('tinyasr_file_push failed');
    expect(failed.finishedAt).not.toBeNull();
    expect(failed.project).not.toBeNull();
    expect(failed.project!.status).toBe('ready');
    expect(failed.project!.segments.map((s) => s.text)).toEqual(['یک دو']);
    expect(failed.project!.notes).toMatch(/failed before the end of the file/);
    expect(failed.project!.error).toBe('tinyasr_file_push failed');
    expect(await getProject(job.projectId)).toEqual(failed.project);
  });

  it('a failure without any partial words records the error and saves nothing', async () => {
    mocks.decodeMedia.mockRejectedValue(new Error('Unsupported codec'));
    const job = addJob('weird.wav');
    await waitFor('error', () => batchController.get(job.id)?.status === 'error');
    const failed = batchController.get(job.id)!;
    expect(failed).toMatchObject({ status: 'error', error: 'Unsupported codec', project: null, etaSec: null });
    expect(mocks.runFile).not.toHaveBeenCalled();
    expect(await getProject(job.projectId)).toBeNull();
  });

  it('retry re-queues a failed job with a fresh project id and deletes the old partial project; the decoder runs again', async () => {
    let oldId = '';
    mocks.decodeMedia.mockImplementation(okDecode(decoded(4)));
    mocks.runFile.mockImplementationOnce(async (opts: RunFileOptions) => {
      opts.onStage?.('transcribing');
      opts.onPieces?.([[w('ناقص', 0, 1)]]);
      opts.onTranscribeProgress?.({ position: 2, progress: 0.5, rtf: 0.2 });
      await new Promise((r) => setTimeout(r, 5));
      throw new Error('network lost while installing');
    });
    const job = addJob('retry.wav');
    await waitFor('error', () => batchController.get(job.id)?.status === 'error');
    oldId = batchController.get(job.id)!.project!.id;
    expect(await getProject(oldId)).not.toBeNull();
    expect((await listProjectSummaries()).map((s) => s.id)).toEqual([oldId]);

    mocks.runFile.mockImplementation(okRun([[w('کامل', 0, 1), w('شد', 1, 2)]]));
    batchController.retry(job.id);
    // retry() resets the row synchronously before the queue picks it up again
    expect(batchController.get(job.id)!.projectId).not.toBe(oldId);
    await waitFor('retry done', () => batchController.get(job.id)?.status === 'done');

    const done = batchController.get(job.id)!;
    expect(done.projectId).not.toBe(oldId);
    expect(done.project!.id).toBe(done.projectId);
    expect(done.project!.segments.map((s) => s.text)).toEqual(['کامل شد']);
    expect(done.error).toBeNull();
    expect(mocks.decodeMedia).toHaveBeenCalledTimes(2); // scratch was cleared by the failure
    await waitFor('old partial deleted', async () => (await getProject(oldId)) === null);
    const summaries = await listProjectSummaries();
    expect(summaries.map((s) => s.id)).toEqual([done.projectId]);
  });

  it('retry is ignored for jobs that are not failed or cancelled', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(2)));
    mocks.runFile.mockImplementation(pausingRun([]));
    const job = addJob('busy.wav', { languageMode: 'manual', manualLang: 'fa' });
    await waitFor('running', () => batchController.get(job.id)?.status === 'running');
    const before = batchController.get(job.id)!;
    batchController.retry(job.id);
    expect(batchController.get(job.id)).toMatchObject({ status: 'running', projectId: before.projectId });
    batchController.cancel(job.id);
    await waitFor('cancelled', () => batchController.get(job.id)?.status === 'cancelled');
  });
});

describe('queue management', () => {
  it('runs jobs sequentially, lets queued jobs be edited or dropped, and aborts only the running job on cancelAll', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(2)));
    let releaseFirst!: () => void;
    mocks.runFile.mockImplementationOnce(
      (opts: RunFileOptions) =>
        new Promise<RunFileResult>((_resolve, reject) => {
          opts.onStage?.('transcribing');
          releaseFirst = () => reject(new DOMException('cancelled', 'AbortError'));
          opts.signal?.addEventListener('abort', () => reject(new DOMException('cancelled', 'AbortError')), { once: true });
        }),
    );
    const a = addJob('a.wav');
    const b = addJob('b.wav');
    const c = addJob('c.wav');
    expect(batchController.getJobs().map((j) => j.name)).toEqual(['a.wav', 'b.wav', 'c.wav']);

    await waitFor('a running in transcribing', () => batchController.get(a.id)?.stage === 'transcribing');
    expect(batchController.isRunning()).toBe(true);
    expect(batchController.currentJobId()).toBe(a.id);
    expect(batchController.get(a.id)!.status).toBe('running');
    expect(batchController.get(b.id)!.status).toBe('queued');
    expect(batchController.get(c.id)!.status).toBe('queued');

    // queued jobs can be edited; the running one cannot
    batchController.setOptions(b.id, { quality: 'fast', hints: 'اصطلاح', languageMode: 'manual', manualLang: 'fa' });
    expect(batchController.get(b.id)!.options).toMatchObject({ quality: 'fast', hints: 'اصطلاح', languageMode: 'manual', manualLang: 'fa' });
    batchController.setOptions(a.id, { quality: 'accurate' });
    expect(batchController.get(a.id)!.options.quality).toBe('balanced');
    batchController.setOptions('missing', { hints: 'x' }); // no-op

    // removing a running or queued job via remove() is ignored; cancel() drops a queued job
    batchController.remove(a.id);
    batchController.remove(b.id);
    expect(batchController.get(a.id)).toBeDefined();
    expect(batchController.get(b.id)).toBeDefined();
    batchController.cancel(b.id);
    expect(batchController.get(b.id)).toBeUndefined();
    expect(batchController.getJobs().map((j) => j.name)).toEqual(['a.wav', 'c.wav']);

    // cancelAll drops queued jobs and aborts the running one
    expect(releaseFirst).toBeDefined();
    batchController.cancelAll();
    await waitFor('a cancelled and queue idle', () => batchController.get(a.id)?.status === 'cancelled' && !batchController.isRunning());
    expect(batchController.get(c.id)).toBeUndefined();
    expect(batchController.getJobs().map((j) => j.name)).toEqual(['a.wav']);
    expect(batchController.currentJobId()).toBeNull();
    expect(mocks.runFile).toHaveBeenCalledTimes(1); // b and c never started

    // finished rows can be removed individually or all at once
    batchController.remove(a.id);
    expect(batchController.getJobs()).toEqual([]);
  });

  it('clearFinished keeps active rows and drops done/error/cancelled ones', async () => {
    mocks.decodeMedia.mockImplementation(okDecode(decoded(2)));
    mocks.runFile.mockImplementation(okRun([[w('سلام', 0, 1)]]));
    const done = addJob('one.wav');
    await waitFor('first done', () => batchController.get(done.id)?.status === 'done');

    mocks.runFile.mockImplementation(pausingRun([]));
    const active = addJob('two.wav');
    const queued = addJob('three.wav');
    await waitFor('active transcribing', () => batchController.get(active.id)?.stage === 'transcribing');

    batchController.clearFinished();
    expect(batchController.getJobs().map((j) => j.id)).toEqual([active.id, queued.id]);

    batchController.cancel(active.id);
    batchController.cancel(queued.id);
    await waitFor('idle', () => !batchController.isRunning());
    expect(batchController.get(active.id)?.status).toBe('cancelled');
    expect(batchController.get(queued.id)).toBeUndefined();
  });
});

describe('helpers', () => {
  it('looksLikeMedia accepts audio/video MIME types and known container extensions only', () => {
    const f = (name: string, type = '') => new File(['x'], name, { type });
    expect(looksLikeMedia(f('voice', 'audio/mpeg'))).toBe(true);
    expect(looksLikeMedia(f('movie', 'video/mp4'))).toBe(true);
    expect(looksLikeMedia(f('clip.WAV'))).toBe(true);
    expect(looksLikeMedia(f('talk.mkv'))).toBe(true);
    expect(looksLikeMedia(f('stream.ts'))).toBe(true);
    expect(looksLikeMedia(f('song.opus'))).toBe(true);
    expect(looksLikeMedia(f('notes.txt'))).toBe(false);
    expect(looksLikeMedia(f('archive.zip', 'application/zip'))).toBe(false);
    expect(looksLikeMedia(f('noext'))).toBe(false);
  });

  it('probe() delegates to the FFmpeg probe with the file name', async () => {
    mocks.probeMediaFile.mockResolvedValue({ duration: 12.5, format: 'matroska,webm', streams: [], usedFallbackCore: true });
    const file = new File(['x'], 'talk.mkv', { type: '' });
    const res = await batchController.probe(file);
    expect(mocks.probeMediaFile).toHaveBeenCalledWith(file, 'talk.mkv');
    expect(res.duration).toBe(12.5);
  });
});
