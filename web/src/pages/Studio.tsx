// Studio / project page: transcript + subtitle editors, player with synced highlight, autosave, exports,
// media attachment and in-place re-transcription.

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { useT } from '../lib/i18n';
import { useSettings, getSettings } from '../lib/settings';
import { useObjectUrl, refreshProjects } from '../lib/hooks';
import {
  deleteMediaFromOpfs,
  getProject,
  mediaKeyFor,
  putProject,
  readMediaFromOpfs,
  saveMediaToOpfs,
} from '../lib/projects/store';
import { asrService } from '../lib/asr/service';
import { ALL_LANGUAGES, languageName, modelById } from '../lib/models/catalog';
import { applyTextStyle } from '../lib/text/persian';
import { buildCues } from '../lib/text/subtitles';
import { countWords } from '../lib/text/segment';
import { formatBytes, formatClock, uid } from '../lib/util';
import type { Cue, ExportFormat, Project, QualityMode, Segment } from '../lib/types';
import { QUALITY_BEAM } from '../lib/types';
import { MediaPlayer, type PlayerSeek } from '../components/MediaPlayer';
import { TranscriptEditor } from '../components/TranscriptEditor';
import { CueEditor } from '../components/CueEditor';
import { ExportDialog } from '../components/ExportDialog';
import { toast } from '../components/Toasts';
import { Button, Modal, ProgressBar, Segmented } from '../components/ui';
import {
  IconAlert,
  IconArrowLeft,
  IconDownload,
  IconFileText,
  IconInfo,
  IconPencil,
  IconRefresh,
  IconSubtitles,
} from '../components/Icons';

type StudioTab = 'transcript' | 'subtitles';
type SaveState = 'saved' | 'saving' | 'error';

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function kindFromFile(file: File): Project['source']['kind'] | null {
  const mime = (file.type || '').toLowerCase();
  if (mime.startsWith('video/')) return 'video';
  if (mime.startsWith('audio/')) return 'audio';
  const ext = (file.name.toLowerCase().split('.').pop() ?? '').trim();
  if (['mp4', 'mov', 'mkv', 'webm', 'avi', 'm4v', 'mpeg', 'mpg', 'ts', 'mts', 'm2ts', 'flv', 'wmv', '3gp', 'ogv'].includes(ext)) return 'video';
  if (['wav', 'mp3', 'm4a', 'aac', 'flac', 'ogg', 'oga', 'opus', 'aiff', 'aif', 'caf', 'wma', 'amr', 'wv'].includes(ext)) return 'audio';
  return null;
}

interface ReDraft {
  file: File;
  mode: 'auto' | 'manual';
  lang: string;
  quality: QualityMode;
  hints: string;
}
interface ReJob extends ReDraft {
  phase: string;
  progress: number;
  detail: string;
}

const PHASE_LABEL: Record<string, string> = {
  decoding: 'Decoding audio…',
  reading: 'Decoding audio…',
  native: 'Decoding audio…',
  probing: 'Reading container with FFmpeg…',
  extracting: 'Extracting audio…',
  detecting: 'Detecting language…',
  model: 'Checking model…',
  transcribing: 'Transcribing…',
  saving: 'Saving project…',
};

export function StudioPage({ projectId }: { projectId: string }) {
  const t = useT();
  const settings = useSettings();
  const [project, setProject] = useState<Project | null>(null);
  const [loading, setLoading] = useState(true);
  const [tab, setTab] = useState<StudioTab>('transcript');
  const [saveState, setSaveState] = useState<SaveState>('saved');
  const [activeTime, setActiveTime] = useState(0);
  const [seek, setSeek] = useState<PlayerSeek | null>(null);
  const [mediaFile, setMediaFile] = useState<File | null>(null);
  const [mediaError, setMediaError] = useState<string | null>(null);
  const [mediaLoading, setMediaLoading] = useState(false);
  const [attaching, setAttaching] = useState(false);
  const [exportOpen, setExportOpen] = useState(false);
  const [exportSubtitles, setExportSubtitles] = useState(false);
  const [exportFormat, setExportFormat] = useState<ExportFormat | undefined>(undefined);
  const [reDraft, setReDraft] = useState<ReDraft | null>(null);
  const [reJob, setReJob] = useState<ReJob | null>(null);
  const reInputRef = useRef<HTMLInputElement>(null);
  const reAbortRef = useRef<AbortController | null>(null);

  const projectRef = useRef<Project | null>(null);
  const dirtyRef = useRef(false);
  const timerRef = useRef<number | null>(null);
  const mediaUrl = useObjectUrl(mediaFile);

  // ---- Load project --------------------------------------------------------------------------------------------
  useEffect(() => {
    let alive = true;
    setLoading(true);
    setProject(null);
    projectRef.current = null;
    dirtyRef.current = false;
    setTab('transcript');
    setActiveTime(0);
    setSaveState('saved');
    void getProject(projectId)
      .then((p) => {
        if (!alive) return;
        projectRef.current = p;
        setProject(p);
        setLoading(false);
      })
      .catch((err) => {
        if (!alive) return;
        setLoading(false);
        setProject(null);
        toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
      });
    return () => {
      alive = false;
    };
  }, [projectId, t]);

  // ---- Autosave (debounced) -------------------------------------------------------------------------------------
  const flush = useCallback(async () => {
    const p = projectRef.current;
    if (!p || !dirtyRef.current) return;
    dirtyRef.current = false;
    try {
      await putProject(p);
      await refreshProjects();
      setSaveState('saved');
    } catch (err) {
      dirtyRef.current = true;
      setSaveState('error');
      toast(t('Changes could not be saved') + ': ' + errMsg(err), 'error');
    }
  }, [t]);

  const updateProject = useCallback((next: Project) => {
    projectRef.current = next;
    dirtyRef.current = true;
    setProject(next);
    setSaveState('saving');
  }, []);

  useEffect(() => {
    if (!project || !dirtyRef.current) return;
    if (timerRef.current) window.clearTimeout(timerRef.current);
    timerRef.current = window.setTimeout(() => {
      timerRef.current = null;
      void flush();
    }, 550);
  }, [project, flush]);

  // Flush pending edits when leaving the page.
  useEffect(
    () => () => {
      if (timerRef.current) window.clearTimeout(timerRef.current);
      timerRef.current = null;
      if (dirtyRef.current && projectRef.current) {
        const p = projectRef.current;
        dirtyRef.current = false;
        void putProject(p).then(() => refreshProjects()).catch(() => undefined);
      }
    },
    [],
  );

  // Warn before closing the tab with unsaved edits.
  useEffect(() => {
    const onBeforeUnload = (e: BeforeUnloadEvent) => {
      if (dirtyRef.current) {
        e.preventDefault();
        e.returnValue = '';
      }
    };
    window.addEventListener('beforeunload', onBeforeUnload);
    return () => window.removeEventListener('beforeunload', onBeforeUnload);
  }, []);

  // ---- Stored media ---------------------------------------------------------------------------------------------
  const mediaKey = project?.source.persisted ? project.source.mediaKey : undefined;
  const persistedFlag = project?.source.persisted;
  const pid = project?.id;

  useEffect(() => {
    let alive = true;
    setMediaError(null);
    if (!persistedFlag || !mediaKey) {
      setMediaLoading(false);
      return;
    }
    setMediaLoading(true);
    void readMediaFromOpfs(mediaKey).then((f) => {
      if (!alive) return;
      setMediaLoading(false);
      if (f) {
        setMediaFile(f);
      } else {
        setMediaFile(null);
        setMediaError(t('The stored media file is missing from this browser. Attach it again to restore playback.'));
      }
    });
    return () => {
      alive = false;
    };
  }, [pid, mediaKey, persistedFlag, t]);

  // Reset attached media when switching to a different project.
  useEffect(() => {
    setMediaFile(null);
    setMediaError(null);
  }, [projectId]);

  const attachMedia = useCallback(
    async (file: File) => {
      const p = projectRef.current;
      if (!p) return;
      setAttaching(true);
      try {
        const url = URL.createObjectURL(file);
        // Validate that the browser can play this container before attaching it for playback.
        const playable = await new Promise<boolean>((resolve) => {
          const el = document.createElement('video');
          const done = (ok: boolean) => {
            el.removeAttribute('src');
            el.load();
            resolve(ok);
          };
          const timer = window.setTimeout(() => done(false), 8000);
          el.preload = 'metadata';
          el.onloadedmetadata = () => {
            window.clearTimeout(timer);
            done(true);
          };
          el.onerror = () => {
            window.clearTimeout(timer);
            done(false);
          };
          el.src = url;
        });
        URL.revokeObjectURL(url);
        setMediaFile(null);
        setMediaError(null);
        let next: Project = { ...p, updatedAt: Date.now() };
        if (playable) setMediaFile(file);
        else {
          setMediaError(t('The browser could not play this file’s container. Transcript playback controls still work.'));
          return;
        }
        const s = getSettings();
        if (file.size <= Math.max(1, s.keepMediaMaxMb) * 1024 * 1024) {
          const key = mediaKeyFor(p.id, file.name);
          const saved = await saveMediaToOpfs(key, file);
          if (saved.persisted) {
            if (p.source.mediaKey && p.source.mediaKey !== key) await deleteMediaFromOpfs(p.source.mediaKey);
            next = { ...next, source: { ...next.source, persisted: true, mediaKey: key, size: file.size, mimeType: file.type || next.source.mimeType, name: file.name } };
          } else {
            toast(t('Media is not stored for playback after reload') + (saved.error ? `: ${saved.error}` : ''), 'warn');
          }
        } else {
          toast(t('Media is played from this file only — it is larger than the {mb} MB storage limit.', { mb: s.keepMediaMaxMb }), 'info');
        }
        updateProject(next);
      } catch (err) {
        setMediaError(errMsg(err));
      } finally {
        setAttaching(false);
      }
    },
    [t, updateProject],
  );

  // ---- Derived data ---------------------------------------------------------------------------------------------
  const cues: Cue[] = useMemo(() => {
    if (!project) return [];
    return project.cues ?? buildCues(project.segments, project.cueSettings);
  }, [project]);

  const activeSeg: Segment | undefined = useMemo(() => {
    if (!project) return undefined;
    return project.segments.find((s) => activeTime >= s.start && activeTime < s.end);
  }, [project, activeTime]);

  const activeCue: Cue | undefined = useMemo(() => cues.find((c) => activeTime >= c.start && activeTime < c.end), [cues, activeTime]);

  const overlayText = useMemo(() => {
    if (!project) return undefined;
    const raw = tab === 'subtitles' ? activeCue?.text : activeSeg?.text;
    if (!raw) return undefined;
    return applyTextStyle(raw, { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits });
  }, [tab, activeCue, activeSeg, settings.normalizePersianDisplay, settings.persianDigits]);

  const markers = useMemo(() => {
    if (!project) return undefined;
    return tab === 'subtitles' ? cues.map((c) => c.start) : project.segments.map((s) => s.start);
  }, [project, tab, cues]);

  const onSeek = useCallback((time: number, play = false) => {
    setActiveTime(time);
    setSeek((prev) => ({ time, nonce: (prev?.nonce ?? 0) + 1, play }));
    // If media is absent the media element cannot play; scroll the active segment/cue into view instead.
    requestAnimationFrame(() => {
      const row = document.querySelector('.segment-row.active, .cue-row.active');
      row?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    });
  }, []);

  // ---- Re-transcription -----------------------------------------------------------------------------------------
  const startReJob = async () => {
    const job = reDraft;
    const p = projectRef.current;
    if (!job || !p) return;
    setReDraft(null);
    const ac = new AbortController();
    reAbortRef.current = ac;
    setReJob({ ...job, phase: 'decoding', progress: 0.01, detail: '' });
    try {
      const res = await asrService.runFile({
        file: job.file,
        name: job.file.name,
        settings: getSettings(),
        languageMode: job.mode,
        manualLang: job.mode === 'manual' ? job.lang : undefined,
        quality: job.quality,
        hints: job.hints,
        signal: ac.signal,
        onStage: (st, detail) => setReJob((r) => (r ? { ...r, phase: st, detail: detail ?? '' } : r)),
        onDecodeProgress: (f) => setReJob((r) => (r ? { ...r, phase: 'decoding', progress: 0.02 + 0.18 * Math.min(1, Math.max(0, f)) } : r)),
        onModelProgress: (mp) =>
          setReJob((r) =>
            r
              ? {
                  ...r,
                  phase: 'model',
                  detail: mp.phase === 'download' ? `${formatBytes(mp.loaded)} / ${formatBytes(mp.total)} — ${mp.sourceLabel}` : '',
                  progress: 0.22 + 0.08 * (mp.phase === 'download' ? (mp.total > 0 ? mp.loaded / mp.total : 0) : 1),
                }
              : r,
          ),
        onTranscribeProgress: (m) => setReJob((r) => (r ? { ...r, phase: 'transcribing', detail: '', progress: 0.3 + 0.68 * Math.min(1, Math.max(0, m.progress)) } : r)),
      });
      const s = getSettings();
      const latest = projectRef.current ?? p;
      let persisted = false;
      let newKey: string | undefined = latest.source.mediaKey;
      let attached: File | null = null;
      if (s.keepSourceMedia && job.file.size <= Math.max(1, s.keepMediaMaxMb) * 1024 * 1024) {
        const key = mediaKeyFor(latest.id, job.file.name);
        const saved = await saveMediaToOpfs(key, job.file);
        if (saved.persisted) {
          persisted = true;
          newKey = saved.mediaKey;
          attached = job.file;
          if (latest.source.mediaKey && latest.source.mediaKey !== newKey) await deleteMediaFromOpfs(latest.source.mediaKey);
        }
      }
      const kind = kindFromFile(job.file) ?? latest.source.kind;
      const next: Project = {
        ...latest,
        updatedAt: Date.now(),
        status: 'ready',
        error: undefined,
        source: {
          ...latest.source,
          kind,
          name: job.file.name,
          mimeType: job.file.type || latest.source.mimeType,
          size: job.file.size,
          duration: res.decoded.duration,
          persisted,
          mediaKey: newKey,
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
        config: { modelId: res.modelId, quality: job.quality, hints: job.hints },
        segments: res.segments,
        originalSegments: res.segments.map((seg) => ({ ...seg, id: uid('seg') })),
        transcribed: true,
        refined: false,
        cues: null,
        stats: {
          words: countWords(res.segments),
          duration: res.decoded.duration,
          rtf: res.rtf,
          inferenceMs: res.inferenceMs,
        },
        notes: undefined,
      };
      if (attached) {
        setMediaFile(attached);
        setMediaError(null);
      } else if (latest.source.mediaKey && latest.source.mediaKey !== newKey) {
        setMediaFile(null);
      }
      setActiveTime(0);
      setTab('transcript');
      updateProject(next);
      toast(t('Transcript replaced.'), 'success');
    } catch (err) {
      if (err instanceof DOMException && err.name === 'AbortError') toast(t('Re-transcription cancelled. The previous transcript was kept.'), 'info');
      else toast(t('Re-transcription failed') + ': ' + errMsg(err), 'error');
    } finally {
      reAbortRef.current = null;
      setReJob(null);
    }
  };

  // ---- Render --------------------------------------------------------------------------------------------------
  if (loading) {
    return (
      <div className="page">
        <div className="skeleton mb-4 h-8 w-64" />
        <div className="grid gap-4 lg:grid-cols-[minmax(0,1fr)_330px]">
          <div className="skeleton h-96" />
          <div className="skeleton h-64" />
        </div>
      </div>
    );
  }

  if (!project) {
    return (
      <div className="page" style={{ maxWidth: 720 }}>
        <div className="card empty">
          <div className="empty-icon">
            <IconFileText size={20} />
          </div>
          <h2 style={{ fontSize: 18 }}>{t('Project not found')}</h2>
          <p style={{ maxWidth: '48ch' }}>
            {t('This project does not exist in this browser’s storage. It may have been deleted or imported from another device.')}
          </p>
          <a href="#/projects" className="btn btn-primary mt-2">
            <IconArrowLeft size={15} />
            {t('Back to Projects')}
          </a>
        </div>
      </div>
    );
  }

  const langLabel = languageName(project.language.asr || project.language.detected || project.language.code, settings.uiLang);
  const modelName = modelById(project.config.modelId)?.nameEn ?? project.config.modelId;
  // A project is incomplete while it is being transcribed (checkpoint draft) and after a cancelled or failed run
  // that kept partial words (those carry a "Partial transcript: …" note; see batch.ts).
  const partialNotes = Boolean(project.notes && project.notes.startsWith('Partial transcript'));
  const interrupted = project.status === 'transcribing' || partialNotes;
  const words = countWords(project.segments);
  const editedCount = project.segments.filter((s) => s.edited).length;
  const qualityLabel = t(project.config.quality === 'fast' ? 'Fast' : project.config.quality === 'accurate' ? 'Accurate' : 'Balanced');

  return (
    <div className="page" style={{ maxWidth: 1260 }}>
      <div className="mb-3">
        <a href="#/projects" className="btn btn-ghost btn-sm" style={{ marginInlineStart: -8 }}>
          <IconArrowLeft size={14} />
          {t('Back to Projects')}
        </a>
      </div>

      <div className="page-head" style={{ marginBottom: 16, alignItems: 'flex-start' }}>
        <div style={{ minWidth: 0, flex: '1 1 320px' }}>
          <input
            className="project-title-input"
            value={project.name}
            aria-label={t('Project name')}
            onChange={(e) => updateProject({ ...project, name: e.target.value, updatedAt: Date.now() })}
            onBlur={(e) => {
              const clean = e.target.value.trim() || t('Untitled project');
              if (clean !== project.name) updateProject({ ...project, name: clean, updatedAt: Date.now() });
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter') e.currentTarget.blur();
            }}
          />
          <div className="mt-2 flex flex-wrap items-center gap-1.5">
            <span className="badge">{formatClock(project.source.duration)}</span>
            <span className="badge">{langLabel}{project.language.mode === 'auto' && project.language.confidence !== undefined ? ` · ${Math.round(project.language.confidence * 100)}%` : ''}</span>
            <span className="badge">{modelName}</span>
            <span className="badge">{t('Quality')}: {qualityLabel} · beam {QUALITY_BEAM[project.config.quality]}</span>
            <span className="badge">{words} {t('words')}</span>
            {interrupted && <span className="badge badge-warn">{t('Interrupted')}</span>}
            {project.refined && <span className="badge badge-accent">{t('Refined')}</span>}
            <span
              className={`badge ${saveState === 'saved' ? 'badge-good' : saveState === 'error' ? 'badge-bad' : ''}`}
              title={t('Edits are saved automatically as you type.')}
              role="status"
              data-save-state={saveState}
            >
              <span className="dot" />
              {saveState === 'saved' ? t('All changes saved locally') : saveState === 'saving' ? t('Saving…') : t('Something went wrong')}
            </span>
          </div>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <Button
            variant="secondary"
            onClick={() => {
              setExportSubtitles(false);
              setExportFormat(settings.lastExportFormat);
              setExportOpen(true);
            }}
          >
            <IconDownload size={15} />
            {t('Export transcript')}
          </Button>
          <Button
            variant="secondary"
            onClick={() => {
              setExportSubtitles(true);
              setExportFormat('srt');
              setExportOpen(true);
            }}
          >
            <IconSubtitles size={15} />
            {t('Export subtitles')}
          </Button>
          <Button variant="ghost" onClick={() => reInputRef.current?.click()}>
            <IconRefresh size={15} />
            {t('Re-transcribe…')}
          </Button>
          <input
            ref={reInputRef}
            type="file"
            className="sr-only"
            tabIndex={-1}
            aria-hidden="true"
            accept="audio/*,video/*,.mkv,.avi,.m4a,.flac,.ogg,.opus,.wav,.mp3,.mp4,.mov,.webm,.ts,.mpeg,.mpg,.m4v"
            onChange={(e) => {
              const f = e.target.files?.[0];
              e.target.value = '';
              if (!f) return;
              if (reJob) {
                toast(t('A re-transcription is already running.'), 'warn');
                return;
              }
              if (!project.segments.length || project.status !== 'ready') {
                // Nothing to lose: start immediately with the project's settings.
                setReDraft({ file: f, mode: project.language.mode, lang: project.language.code || 'fa', quality: project.config.quality, hints: project.config.hints });
                return;
              }
              setReDraft({ file: f, mode: project.language.mode, lang: project.language.code || 'fa', quality: project.config.quality, hints: project.config.hints });
            }}
          />
        </div>
      </div>

      {interrupted && (
        <div className="callout callout-warn mb-4" role="status">
          <IconAlert size={16} />
          <span>{t('This project was interrupted before it finished. The text below is partial; drop the original file again to transcribe it fully.')}</span>
        </div>
      )}
      {project.error && (!interrupted || partialNotes) && (
        <div className="callout callout-bad mb-4" role="alert">
          <IconAlert size={16} />
          <span>
            {t('Error')}: {project.error}
          </span>
        </div>
      )}
      {project.notes && !interrupted && (
        <div className="callout callout-warn mb-4" role="status">
          <IconInfo size={16} />
          <span>{project.notes}</span>
        </div>
      )}
      {reJob && (
        <div className="card card-pad mb-4 grid gap-2.5" role="status" aria-live="polite">
          <div className="flex flex-wrap items-center gap-2">
            <span className="dot" style={{ color: 'var(--accent)' }} />
            <span style={{ fontWeight: 650 }}>
              {t('Re-transcribing')} “{reJob.file.name}” — {t(PHASE_LABEL[reJob.phase] ?? 'Working…')}
            </span>
            <span className="text-xs" style={{ color: 'var(--muted)' }}>
              {reJob.detail}
            </span>
            <Button
              size="sm"
              variant="ghost"
              style={{ marginInlineStart: 'auto' }}
              onClick={() => {
                reAbortRef.current?.abort();
              }}
            >
              {t('Cancel')}
            </Button>
          </div>
          <ProgressBar value={reJob.progress} indeterminate={reJob.phase === 'detecting' || reJob.phase === 'queued'} />
          <div className="text-xs" style={{ color: 'var(--muted)' }}>
            {t('Re-transcribing replaces this project’s text when it finishes.')}
          </div>
        </div>
      )}

      <div className="studio-grid">
        <div className="grid gap-3" style={{ minWidth: 0 }}>
          <div className="flex flex-wrap items-center justify-between gap-2">
            <Segmented
              ariaLabel={t('View')}
              value={tab}
              onChange={setTab}
              options={[
                { value: 'transcript', label: `${t('Transcript')} · ${project.segments.length}`, icon: <IconFileText size={14} /> },
                { value: 'subtitles', label: `${t('Subtitles')} · ${cues.length}`, icon: <IconSubtitles size={14} /> },
              ]}
            />
            <span className="text-xs" style={{ color: 'var(--muted)' }}>
              {t('Edits are saved automatically as you type.')}
              {editedCount > 0 ? ` · ${editedCount} ${t('Edited')}` : ''}
            </span>
          </div>

          {tab === 'transcript' ? (
            <TranscriptEditor project={project} onChange={updateProject} activeTime={activeTime} onSeek={onSeek} playing={false} />
          ) : (
            <CueEditor project={project} onChange={updateProject} activeTime={activeTime} onSeek={onSeek} playing={false} />
          )}
        </div>

        <aside className="grid gap-4" style={{ minWidth: 0 }}>
          <MediaPlayer
            project={project}
            mediaUrl={mediaUrl}
            mediaLoading={mediaLoading}
            onAttach={(f) => void attachMedia(f)}
            attaching={attaching}
            mediaError={mediaError}
            seek={seek}
            onTime={setActiveTime}
            overlayText={tab === 'subtitles' ? overlayText : undefined}
            markers={markers}
            rtl={settings.uiLang === 'fa'}
          />

          <section className="card" aria-labelledby="proj-info-title">
            <div className="card-head">
              <h2 id="proj-info-title" className="card-title">
                <IconPencil size={15} />
                {t('Project details')}
              </h2>
            </div>
            <dl className="px-4 py-2.5" style={{ margin: 0 }}>
              <div className="kv">
                <dt>{t('Source')}</dt>
                <dd title={project.source.name}>{project.source.name}</dd>
              </div>
              <div className="kv">
                <dt>{t('Container')}</dt>
                <dd>
                  {project.source.container || project.source.kind}
                  {project.source.usedFallback ? ` · ${t('FFmpeg fallback')}` : ''}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Language')}</dt>
                <dd>
                  {langLabel} · {project.language.mode === 'auto' ? t('Auto (detect)') : t('Manual')}
                  {project.language.detected && project.language.confidence !== undefined ? ` (${Math.round(project.language.confidence * 100)}%)` : ''}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Model')}</dt>
                <dd>{modelName}</dd>
              </div>
              <div className="kv">
                <dt>{t('Quality')}</dt>
                <dd>
                  {qualityLabel} · beam {QUALITY_BEAM[project.config.quality]}
                </dd>
              </div>
              {project.stats?.rtf ? (
                <div className="kv">
                  <dt>{t('Speed')}</dt>
                  <dd>
                    {t('RTF {r}×', { r: project.stats.rtf.toFixed(2) })}
                    {project.stats.inferenceMs ? ` · ${(project.stats.inferenceMs / 1000).toFixed(1)} s` : ''}
                  </dd>
                </div>
              ) : null}
              <div className="kv">
                <dt>{t('Words')}</dt>
                <dd>
                  {words} · {project.segments.length} {t('segments')}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Media')}</dt>
                <dd>
                  {project.source.persisted && mediaFile
                    ? `${t('Stored on this device')} · ${formatBytes(project.source.size || mediaFile.size)}`
                    : mediaFile
                      ? t('Attached for this session only')
                      : t('Not stored')}
                </dd>
              </div>
              {project.config.hints && (
                <div className="kv">
                  <dt>{t('Hints')}</dt>
                  <dd>{project.config.hints}</dd>
                </div>
              )}
            </dl>
          </section>
        </aside>
      </div>

      <ExportDialog
        project={project}
        open={exportOpen}
        onClose={() => setExportOpen(false)}
        initialFormat={exportFormat}
        onlySubtitles={exportSubtitles}
      />

      {/* Re-transcribe setup */}
      <Modal
        open={Boolean(reDraft)}
        onClose={() => setReDraft(null)}
        title={t('Re-transcribe with different settings?')}
        footer={
          <>
            <Button variant="ghost" onClick={() => setReDraft(null)}>
              {t('Cancel')}
            </Button>
            <Button variant="primary" onClick={() => void startReJob()} data-autofocus>
              {t('Replace transcript')}
            </Button>
          </>
        }
      >
        {reDraft && (
          <div className="grid gap-4">
            <p className="text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.6 }}>
              {t('The current transcript (including your edits) will be replaced. This cannot be undone.')}
            </p>
            <div className="callout callout-warn text-[12.5px]">
              <IconAlert size={15} />
              <span>{t('Custom subtitle cues, speaker labels and the current text are replaced when the new transcription finishes. The original file’s audio is what gets transcribed.')}</span>
            </div>
            <div className="callout text-[12.5px]">
              <IconInfo size={15} />
              <span>
                {t('File')}: <strong>{reDraft.file.name}</strong> · {formatBytes(reDraft.file.size)}
              </span>
            </div>
            <div className="grid gap-3 sm:grid-cols-2">
              <div>
                <div className="field-label">{t('Language')}</div>
                <Segmented
                  ariaLabel={t('Language')}
                  value={reDraft.mode}
                  onChange={(v) => setReDraft({ ...reDraft, mode: v })}
                  options={[
                    { value: 'auto', label: t('Auto') },
                    { value: 'manual', label: t('Manual') },
                  ]}
                  small
                />
                {reDraft.mode === 'manual' && (
                  <select
                    className="select mt-2"
                    aria-label={t('Manual')}
                    value={reDraft.lang}
                    onChange={(e) => setReDraft({ ...reDraft, lang: e.target.value })}
                  >
                    {ALL_LANGUAGES.map((l) => (
                      <option key={l.code} value={l.code}>
                        {languageName(l.code, settings.uiLang)}
                      </option>
                    ))}
                  </select>
                )}
              </div>
              <div>
                <label className="field-label" htmlFor="re-quality">
                  {t('Quality mode')}
                </label>
                <select id="re-quality" className="select" value={reDraft.quality} onChange={(e) => setReDraft({ ...reDraft, quality: e.target.value as QualityMode })}>
                  <option value="fast">{t('Fast — beam 1')}</option>
                  <option value="balanced">{t('Balanced — beam 2')}</option>
                  <option value="accurate">{t('Accurate — beam 4')}</option>
                </select>
              </div>
            </div>
            <div>
              <label className="field-label" htmlFor="re-hints">
                {t('Vocabulary hints')} <span style={{ fontWeight: 400, color: 'var(--muted)' }}>({t('Optional')})</span>
              </label>
              <input
                id="re-hints"
                className="input"
                value={reDraft.hints}
                maxLength={200}
                onChange={(e) => setReDraft({ ...reDraft, hints: e.target.value })}
                placeholder={t('Names, titles or topics TinyASR should expect (optional)')}
              />
            </div>
          </div>
        )}
      </Modal>
    </div>
  );
}
