// Audio & Video page: drop zone, transcription options for new files, multi-track inspector and the job queue.

import { useEffect, useMemo, useRef, useState } from 'react';
import { useT } from '../lib/i18n';
import { useBatchJobs, useInstalledModels } from '../lib/hooks';
import { useSettings } from '../lib/settings';
import { batchController, looksLikeMedia, type BatchJob, type JobOptions } from '../lib/asr/batch';
import { probeMediaFile } from '../lib/audio/decode';
import type { AudioStreamInfo, ProbeResult } from '../lib/audio/ffmpeg';
import { ALL_LANGUAGES, languageName, modelForLanguage, normLang } from '../lib/models/catalog';
import { asrService } from '../lib/asr/service';
import { navigate } from '../lib/router';
import { formatBytes, formatClock, formatRelativeTime } from '../lib/util';
import { toast } from '../components/Toasts';
import { Button, Modal, ProgressBar, Segmented, Switch } from '../components/ui';
import {
  IconAlert,
  IconAudio,
  IconCheck,
  IconClock,
  IconFilm,
  IconFolder,
  IconInfo,
  IconRefresh,
  IconUpload,
  IconX,
} from '../components/Icons';

const LARGE_FILE_MB = 1024;

function stageInfo(job: BatchJob, t: (k: string, v?: Record<string, string | number>) => string): { label: string; detail: string } {
  let label: string;
  let detail = job.detail;
  switch (job.stage) {
    case 'queued':
      label = t('Queued');
      break;
    case 'decoding':
      label = t('Decoding audio…');
      break;
    case 'probing':
      label = t('Reading container with FFmpeg…');
      break;
    case 'extracting':
      label = t('Extracting audio…');
      break;
    case 'detecting':
      label = t('Detecting language…');
      break;
    case 'model':
      if (job.modelProgress && job.modelProgress.phase === 'download') label = t('Downloading model…');
      else label = t('Checking model…');
      break;
    case 'transcribing':
      label = t('Transcribing…');
      break;
    case 'saving':
      label = t('Saving project…');
      break;
    case 'done':
    default:
      label = t('Done');
      break;
  }
  if (job.status === 'error') {
    label = t('Failed');
    detail = '';
  } else if (job.status === 'cancelled') {
    label = t('Cancelled');
  }
  return { label, detail };
}

function languageText(code: string, uiLang: 'en' | 'fa'): string {
  return code ? languageName(code, uiLang) : '';
}

export function AudioVideoPage() {
  const t = useT();
  const settings = useSettings();
  const jobs = useBatchJobs();
  const installed = useInstalledModels();
  const inputRef = useRef<HTMLInputElement>(null);
  const inspectRef = useRef<HTMLInputElement>(null);
  const [drag, setDrag] = useState(false);
  const [mode, setMode] = useState<'auto' | 'manual'>(settings.autoDetectLanguage ? 'auto' : 'manual');
  const [manualLang, setManualLang] = useState('fa');
  const [quality, setQuality] = useState<JobOptions['quality']>(settings.quality);
  const [hints, setHints] = useState('');
  const [saveMedia, setSaveMedia] = useState(settings.keepSourceMedia);
  const [availableCodes, setAvailableCodes] = useState<string[]>([]);
  const [inspecting, setInspecting] = useState(false);
  const [probe, setProbe] = useState<{ file: File; result: ProbeResult } | null>(null);
  const [selectedStream, setSelectedStream] = useState<number | null>(null);
  const dragDepth = useRef(0);

  // Languages from installed/bundled packs first, then every language TinyASR can recognize (packs download on demand).
  useEffect(() => {
    let alive = true;
    void asrService.availableModels().then((a) => {
      if (alive) setAvailableCodes(a.codes);
    });
    return () => {
      alive = false;
    };
  }, [installed.length]);

  const manualModel = useMemo(() => modelForLanguage(manualLang), [manualLang]);
  const manualInstalled = useMemo(
    () => (manualModel ? availableCodes.some((c) => normLang(c) === normLang(manualModel.lang)) : false),
    [manualModel, availableCodes],
  );

  const langOptions = useMemo(() => {
    const codes = [...new Set([...availableCodes, ...ALL_LANGUAGES.map((l) => l.code)])];
    const seen = new Set<string>();
    return codes
      .filter((c) => {
        const n = normLang(c);
        if (seen.has(n)) return false;
        seen.add(n);
        return true;
      })
      .map((code) => ({ code, label: languageName(code, settings.uiLang), ready: availableCodes.some((c) => normLang(c) === normLang(code)) }))
      .sort((a, b) => Number(b.ready) - Number(a.ready) || a.label.localeCompare(b.label, settings.uiLang === 'fa' ? 'fa' : 'en'));
  }, [availableCodes, settings.uiLang]);

  const override = (): Partial<JobOptions> => ({
    languageMode: mode,
    manualLang: mode === 'manual' ? manualLang : undefined,
    quality,
    hints: hints.trim(),
    saveMedia,
  });

  const addFiles = (list: File[], extra: Partial<JobOptions> = {}) => {
    const all = [...list];
    const media = all.filter(looksLikeMedia);
    if (media.length < all.length) toast(t('No audio or video files were recognized. Try MP3, WAV, M4A, MP4, MOV or MKV.'), 'warn');
    if (!media.length) return;
    batchController.add(media, { ...override(), ...extra });
    for (const f of media) {
      if (f.size > LARGE_FILE_MB * 1024 * 1024) toast(t('File exceeds {mb} MB — this may use a lot of memory in the browser.', { mb: LARGE_FILE_MB }), 'warn');
    }
  };

  const onDrop = (e: React.DragEvent) => {
    e.preventDefault();
    dragDepth.current = 0;
    setDrag(false);
    const files = [...(e.dataTransfer?.files ?? [])];
    if (files.length) addFiles(files);
  };

  // ---- multi-track inspector ------------------------------------------------------------------------------------
  const inspectFile = async (file: File) => {
    setInspecting(true);
    try {
      const result = await probeMediaFile(file, file.name);
      if (!result.audio.length) {
        toast(t('No audio track was found in this file.'), 'error');
      } else if (result.audio.length === 1) {
        addFiles([file], { forceFallback: true, streamIndex: result.audio[0].index });
        toast(t('Added “{name}” using audio track {n}.', { name: file.name, n: result.audio[0].index }), 'success');
      } else {
        setSelectedStream(result.audio.find((s) => s.default)?.index ?? result.audio[0].index);
        setProbe({ file, result });
      }
    } catch (err) {
      toast(t('This file could not be read by FFmpeg: {err}', { err: err instanceof Error ? err.message : String(err) }), 'error');
    } finally {
      setInspecting(false);
    }
  };

  const confirmTrack = () => {
    if (!probe || selectedStream === null) return;
    addFiles([probe.file], { forceFallback: true, streamIndex: selectedStream });
    setProbe(null);
  };

  const active = jobs.filter((j) => j.status === 'queued' || j.status === 'running');
  const finished = jobs.filter((j) => j.status !== 'queued' && j.status !== 'running');

  return (
    <div className="page av-page" style={{ maxWidth: 1060 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Audio & Video')}</div>
          <h1 className="page-title">{t('Transcribe audio & video')}</h1>
          <p className="page-sub">
            {t('Files are decoded and recognized locally. Drop several at once — they are processed one after another.')}
          </p>
        </div>
      </div>

      {/* Options for files added next */}
      <section className="card av-options" aria-labelledby="job-options-title">
        <div className="card-head">
          <h2 id="job-options-title" className="card-title">
            {t('Transcription options')}
          </h2>
          <span className="text-xs" style={{ color: 'var(--muted)' }}>
            {t('These apply to files you add next.')}
          </span>
        </div>
        <div className="card-pad grid gap-4 md:grid-cols-2 lg:grid-cols-4">
          <div>
            <div className="field-label">{t('Language')}</div>
            <Segmented
              ariaLabel={t('Language')}
              value={mode}
              onChange={setMode}
              options={[
                { value: 'auto', label: t('Auto') },
                { value: 'manual', label: t('Manual') },
              ]}
              small
            />
            {mode === 'manual' && (
              <div className="mt-2">
                <select className="select select-sm" aria-label={t('Manual')} value={manualLang} onChange={(e) => setManualLang(e.target.value)}>
                  {langOptions.map((o) => (
                    <option key={o.code} value={o.code}>
                      {o.label}
                      {o.ready ? '' : ` (${t('downloads on first use')})`}
                    </option>
                  ))}
                </select>
                {manualModel && !manualInstalled && (
                  <div className="field-hint">
                    {t('The {name} pack will be downloaded on first use.', { name: manualModel.model.nameEn })}
                  </div>
                )}
              </div>
            )}
          </div>
          <div>
            <label className="field-label" htmlFor="av-quality">
              {t('Quality mode')}
            </label>
            <select id="av-quality" className="select" value={quality} onChange={(e) => setQuality(e.target.value as JobOptions['quality'])}>
              <option value="fast">{t('Fast — beam 1')}</option>
              <option value="balanced">{t('Balanced — beam 2')}</option>
              <option value="accurate">{t('Accurate — beam 4')}</option>
            </select>
            <div className="field-hint">{t('Higher beams are more accurate but slower. Beam 4 also applies TinyASR’s paragraph model.')}</div>
          </div>
          <div>
            <label className="field-label" htmlFor="av-hints">
              {t('Vocabulary hints')} <span style={{ fontWeight: 400, color: 'var(--muted)' }}>({t('Optional')})</span>
            </label>
            <input
              id="av-hints"
              className="input"
              value={hints}
              onChange={(e) => setHints(e.target.value)}
              placeholder={t('Names, titles or topics TinyASR should expect (optional)')}
              maxLength={200}
            />
          </div>
          <div>
            <div className="field-label">{t('Source media')}</div>
            <div className="switch-row" style={{ padding: 0, borderTop: 'none', alignItems: 'center' }}>
              <div>
                <div className="sw-title" style={{ fontSize: 13 }}>
                  {t('Save source media for playback')}
                </div>
                <div className="sw-desc">{t('Keep it')} ≤ {settings.keepMediaMaxMb} MB · OPFS</div>
              </div>
              <Switch label={t('Save source media for playback')} checked={saveMedia} onChange={setSaveMedia} />
            </div>
          </div>
        </div>
      </section>

      {/* Dropzone */}
      <div
        className={`dropzone${drag ? ' drag' : ''}`}
        role="button"
        tabIndex={0}
        aria-label={t('Drop audio or video files here')}
        onClick={() => inputRef.current?.click()}
        onKeyDown={(e) => {
          if (e.key === 'Enter' || e.key === ' ') {
            e.preventDefault();
            inputRef.current?.click();
          }
        }}
        onDragEnter={(e) => {
          e.preventDefault();
          dragDepth.current++;
          setDrag(true);
        }}
        onDragOver={(e) => e.preventDefault()}
        onDragLeave={(e) => {
          e.preventDefault();
          dragDepth.current = Math.max(0, dragDepth.current - 1);
          if (dragDepth.current === 0) setDrag(false);
        }}
        onDrop={onDrop}
      >
        <div className="dropzone-icon">
          <IconUpload size={22} />
        </div>
        <div style={{ fontWeight: 650, fontSize: 15 }}>{t('Drop audio or video files here')}</div>
        <div className="text-sm" style={{ color: 'var(--muted)', maxWidth: '62ch' }}>
          {t('or click to browse. MP3, WAV, M4A, FLAC, OGG, MP4, MOV, MKV, WebM, AVI, MPEG, TS — up to several hours each.')}
        </div>
        <input
          ref={inputRef}
          type="file"
          multiple
          className="sr-only"
          tabIndex={-1}
          aria-hidden="true"
          accept="audio/*,video/*,.mkv,.avi,.m4a,.flac,.ogg,.opus,.wav,.mp3,.mp4,.mov,.webm,.ts,.mpeg,.mpg,.m4v"
          onChange={(e) => {
            const list = [...(e.target.files ?? [])];
            if (list.length) addFiles(list);
            e.target.value = '';
          }}
        />
        <div className="mt-1.5 flex flex-wrap items-center justify-center gap-2" onClick={(e) => e.stopPropagation()}>
          <Button variant="secondary" size="sm" onClick={() => inputRef.current?.click()}>
            <IconUpload size={14} />
            {t('Choose files')}
          </Button>
          <Button variant="ghost" size="sm" onClick={() => inspectRef.current?.click()} loading={inspecting}>
            <IconAudio size={14} />
            {t('Inspect tracks')}
          </Button>
          <input
            ref={inspectRef}
            type="file"
            className="sr-only"
            tabIndex={-1}
            aria-hidden="true"
            accept="audio/*,video/*,.mkv,.avi,.m4a,.flac,.ogg,.opus,.wav,.mp3,.mp4,.mov,.webm,.ts,.mpeg,.mpg,.m4v"
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) void inspectFile(f);
              e.target.value = '';
            }}
          />
        </div>
      </div>

      {/* Queue */}
      <section className="card av-queue" aria-labelledby="queue-title">
        <div className="card-head">
          <h2 id="queue-title" className="card-title">
            {t('Queue')}
            {active.length > 0 && <span className="badge badge-accent">{active.length}</span>}
          </h2>
          {jobs.length > 0 && (
            <div className="flex flex-wrap gap-2">
              {active.length > 0 && (
                <Button variant="ghost" size="sm" onClick={() => batchController.cancelAll()}>
                  {t('Cancel all')}
                </Button>
              )}
              {finished.length > 0 && (
                <Button variant="ghost" size="sm" onClick={() => batchController.clearFinished()}>
                  {t('Clear finished')}
                </Button>
              )}
            </div>
          )}
        </div>

        {jobs.length === 0 ? (
          <div className="empty">
            <div className="empty-icon">
              <IconFolder size={20} />
            </div>
            <h3>{t('Nothing queued')}</h3>
            <p style={{ maxWidth: '56ch' }}>
              {t('Processing happens on this device. Large files may take a while; you can keep using other tabs of the app.')}
            </p>
          </div>
        ) : (
          <div>
            {jobs.map((job) => {
              const { label, detail } = stageInfo(job, t);
              const isVideo = job.mime.startsWith('video/');
              const st = job.status;
              const dur = job.duration || 0;
              const pos = Math.min(job.position, dur || job.position);
              return (
                <div key={job.id} className="job-row" data-job-id={job.id} data-job-status={st} data-job-stage={job.stage}>
                  <div className="job-icon">{isVideo ? <IconFilm size={17} /> : <IconAudio size={17} />}</div>
                  <div style={{ minWidth: 0 }}>
                    <div className="job-name" title={job.name}>
                      {job.name}
                    </div>
                    <div className="job-meta">
                      <span>{formatBytes(job.size)}</span>
                      {dur > 0 && <span>{formatClock(dur)}</span>}
                      {job.options.languageMode === 'manual' && job.options.manualLang ? (
                        <span>{languageText(job.options.manualLang, settings.uiLang)}</span>
                      ) : (
                        <span>{t('Auto (detect)')}</span>
                      )}
                      <span>{t('Quality')}: {t(job.options.quality === 'fast' ? 'Fast' : job.options.quality === 'accurate' ? 'Accurate' : 'Balanced')}</span>
                      {st === 'done' && job.project && (
                        <span>
                          {job.project.language.asr || job.project.language.code
                            ? languageText(job.project.language.asr || job.project.language.code, settings.uiLang)
                            : ''}
                          {job.project.language.confidence !== undefined && job.project.language.mode === 'auto'
                            ? ` ${Math.round(job.project.language.confidence * 100)}%`
                            : ''}
                        </span>
                      )}
                      {st === 'done' && job.rtf > 0 && <span>{t('RTF {r}×', { r: job.rtf.toFixed(2) })}</span>}
                      {st === 'done' && job.finishedAt && <span>{formatRelativeTime(job.finishedAt)}</span>}
                      {st === 'running' && job.rtf > 0 && job.stage === 'transcribing' && <span>{t('RTF {r}×', { r: job.rtf.toFixed(2) })}</span>}
                    </div>

                    {st === 'running' && (
                      <>
                        <div className="job-status-line">
                          <span className="inline-flex items-center gap-1.5" style={{ color: 'var(--ink-2)', fontWeight: 600 }}>
                            <span className="dot" style={{ color: 'var(--accent)' }} />
                            {label}
                            {detail ? <span style={{ fontWeight: 400, color: 'var(--muted)' }}>· {detail}</span> : null}
                          </span>
                          {job.etaSec !== null && job.etaSec > 0 && <span style={{ color: 'var(--muted)' }}>{t('ETA {t}', { t: formatClock(job.etaSec) })}</span>}
                          {dur > 0 && job.stage === 'transcribing' && (
                            <span style={{ color: 'var(--muted)' }}>
                              {t('{a} of {b} processed', { a: formatClock(pos), b: formatClock(dur) })}
                            </span>
                          )}
                        </div>
                        <div className="mt-2">
                          <ProgressBar value={job.progress} indeterminate={job.stage === 'detecting' || (job.stage === 'model' && !job.modelProgress)} />
                        </div>
                      </>
                    )}

                    {st === 'queued' && (
                      <div className="job-status-line">
                        <span className="inline-flex items-center gap-1.5" style={{ color: 'var(--muted)' }}>
                          <IconClock size={13} /> {label}
                        </span>
                      </div>
                    )}

                    {st === 'error' && (
                      <div className="callout callout-bad mt-2 text-[12.5px]" role="alert">
                        <IconAlert size={15} />
                        <span style={{ overflowWrap: 'anywhere' }}>{job.error || t('Something went wrong')}</span>
                      </div>
                    )}

                    {st === 'cancelled' && (
                      <div className="job-status-line">
                        <span className="badge badge-warn">{label}</span>
                        <span style={{ color: 'var(--muted)' }}>{job.detail}</span>
                      </div>
                    )}

                    {st === 'done' && (
                      <div className="job-status-line">
                        <span className="badge badge-good">
                          <IconCheck size={12} /> {label}
                        </span>
                        <span style={{ color: 'var(--muted)' }}>
                          {job.project?.stats?.words ?? 0} {t('words')}
                          {job.project?.source.persisted ? ` · ${t('Media stored on this device for playback.')}` : ''}
                        </span>
                        {job.warnings.map((w, i) => (
                          <span key={i} className="badge badge-warn" title={w}>
                            <IconInfo size={11} /> {w}
                          </span>
                        ))}
                      </div>
                    )}
                  </div>

                  <div className="job-actions">
                    {(st === 'queued' || st === 'running') && (
                      <Button size="sm" variant="ghost" onClick={() => batchController.cancel(job.id)}>
                        <IconX size={13} />
                        {t('Cancel')}
                      </Button>
                    )}
                    {(st === 'done' || ((st === 'error' || st === 'cancelled') && job.project && job.project.segments.length > 0)) && job.project && (
                      <Button size="sm" variant={st === 'done' ? 'primary' : 'secondary'} onClick={() => navigate(`/project/${encodeURIComponent(job.project!.id)}`)}>
                        <IconFolder size={13} />
                        {st === 'done' ? t('Open transcript') : t('Open partial transcript')}
                      </Button>
                    )}
                    {(st === 'error' || st === 'cancelled') && (
                      <Button size="sm" variant="secondary" onClick={() => batchController.retry(job.id)}>
                        <IconRefresh size={13} />
                        {t('Retry')}
                      </Button>
                    )}
                    {(st === 'done' || st === 'error' || st === 'cancelled') && (
                      <Button size="sm" variant="ghost" iconOnly onClick={() => batchController.remove(job.id)} aria-label={t('Remove from queue')} title={t('Remove from queue')}>
                        <IconX size={14} />
                      </Button>
                    )}
                  </div>
                </div>
              );
            })}
          </div>
        )}
      </section>

      <p className="mt-4 flex items-start gap-2 text-xs" style={{ color: 'var(--muted)', maxWidth: '78ch' }}>
        <IconInfo size={14} />
        <span>
          {t('Processing happens on this device. Large files may take a while; you can keep using other tabs of the app.')}{' '}
          {t('Partial transcripts are checkpointed while a long file is transcribed; if you cancel, what was recognized so far is kept in Projects.')}
        </span>
      </p>

      {/* Track picker */}
      <Modal
        open={Boolean(probe)}
        onClose={() => setProbe(null)}
        title={t('Choose an audio track')}
        footer={
          <>
            <Button variant="ghost" onClick={() => setProbe(null)}>
              {t('Cancel')}
            </Button>
            <Button variant="primary" onClick={confirmTrack} disabled={selectedStream === null}>
              {t('Add file')}
            </Button>
          </>
        }
      >
        {probe && (
          <div className="grid gap-3">
            <p className="text-sm" style={{ color: 'var(--muted)' }}>
              {t('“{name}” contains {n} audio tracks. Choose which one to transcribe. The file will be decoded with the local FFmpeg fallback so the selected track is used.', {
                name: probe.file.name,
                n: probe.result.audio.length,
              })}
            </p>
            <div className="grid gap-2" role="radiogroup" aria-label={t('Audio track')}>
              {probe.result.audio.map((s: AudioStreamInfo) => (
                <label
                  key={s.index}
                  className="flex cursor-pointer items-start gap-3 rounded-xl border p-3"
                  style={{
                    borderColor: selectedStream === s.index ? 'var(--accent)' : 'var(--line)',
                    background: selectedStream === s.index ? 'var(--accent-soft)' : 'var(--surface)',
                  }}
                >
                  <input
                    type="radio"
                    name="audio-track"
                    className="mt-1"
                    checked={selectedStream === s.index}
                    onChange={() => setSelectedStream(s.index)}
                  />
                  <span style={{ minWidth: 0 }}>
                    <span style={{ fontWeight: 650 }}>
                      {t('Track {n}', { n: s.index })} · {s.codec}
                      {s.default ? ` · ${t('Default track')}` : ''}
                    </span>
                    <span className="block text-xs" style={{ color: 'var(--muted)' }}>
                      {s.channels} ch · {(s.sampleRate / 1000).toFixed(s.sampleRate % 1000 === 0 ? 0 : 1)} kHz
                      {s.language ? ` · ${s.language}` : ''}
                      {s.title ? ` · ${s.title}` : ''}
                    </span>
                  </span>
                </label>
              ))}
            </div>
            <div className="text-xs" style={{ color: 'var(--muted)' }}>
              {probe.result.format || 'media'} · {formatClock(probe.result.duration)} · {probe.result.videoStreams} {t('video stream(s)')}
            </div>
          </div>
        )}
      </Modal>
    </div>
  );
}
