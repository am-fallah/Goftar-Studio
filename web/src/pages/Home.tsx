// Home: a calm, practical workspace — capture actions, recent projects, system status and installed packs.

import { useEffect, useMemo, useRef, useState } from 'react';
import { navigate } from '../lib/router';
import { useT } from '../lib/i18n';
import { useInstalledModels, useOnline, useProjects } from '../lib/hooks';
import { useSettings } from '../lib/settings';
import { BUNDLED_PREVIEW_MODELS, estimateStorage, type StorageEstimate } from '../lib/models/store';
import { ASR_MODELS, languageName, UPSTREAM } from '../lib/models/catalog';
import { batchController, looksLikeMedia } from '../lib/asr/batch';
import { probeWasm } from '../lib/diagnostics';
import { formatBytes } from '../lib/util';
import { toast } from '../components/Toasts';
import { ProjectCard } from '../components/ProjectCard';
import { Button } from '../components/ui';
import {
  IconAlert,
  IconAudio,
  IconChevronRight,
  IconCube,
  IconFolder,
  IconLock,
  IconMic,
  IconSettings,
  IconUpload,
} from '../components/Icons';

export function HomePage() {
  const t = useT();
  const settings = useSettings();
  const online = useOnline();
  const { rows, loaded } = useProjects();
  const installed = useInstalledModels();
  const inputRef = useRef<HTMLInputElement>(null);
  const [storage, setStorage] = useState<StorageEstimate | null>(null);
  const wasm = useMemo(() => probeWasm(), []);

  useEffect(() => {
    let alive = true;
    void estimateStorage().then((s) => {
      if (alive) setStorage(s);
    });
    return () => {
      alive = false;
    };
  }, [rows.length]);

  const recent = rows.slice(0, 3);
  const installedIds = useMemo(() => new Set([...installed.map((m) => m.id), ...BUNDLED_PREVIEW_MODELS]), [installed]);
  const installedModelsBytes = installed.reduce((n, m) => n + m.rawBytes, 0);
  const offlinePacks = ASR_MODELS.filter((m) => installedIds.has(m.id));
  const totalWords = rows.reduce((n, r) => n + r.words, 0);

  const addFiles = (list: FileList | File[]) => {
    const all = [...list];
    const media = all.filter(looksLikeMedia);
    const rejected = all.length - media.length;
    if (rejected) toast(t('No audio or video files were recognized. Try MP3, WAV, M4A, MP4, MOV or MKV.'), 'warn');
    if (media.length) {
      batchController.add(media);
      navigate('/audio');
    }
  };

  const persistent = storage?.persisted === true;

  return (
    <div className="page home-page">
      <header className="home-head">
        <div className="home-intro">
          <div className="eyebrow">{t('Workspace')}</div>
          <h1 id="hero-title" className="home-title">
            {t('Speech to text, entirely in your browser.')}
          </h1>
          <p className="lead">
            {t(
              "Goftar Studio runs Telegram's TinyASR speech engine locally with WebAssembly. Your audio, video and transcripts never touch a server — there is no server.",
            )}
          </p>
        </div>
        <div className="home-head-status">
          <span className="badge badge-accent">
            <IconCube size={12} /> TinyASR · WebAssembly
          </span>
          <span className="badge">
            <span className="dot" style={{ color: online ? 'var(--good)' : 'var(--warn)' }} />
            {online ? t('100% on-device') : t('Offline')}
          </span>
        </div>
      </header>

      <section className="capture-grid" aria-label={t('Quick actions')}>
        <button type="button" className="capture-action capture-action-primary" onClick={() => navigate('/live')}>
          <span className="capture-icon">
            <IconMic size={18} />
          </span>
          <span className="capture-copy">
            <strong>{t('Start recording')}</strong>
            <span>{t('Speak naturally. Text appears as you talk and is refined when you stop.')}</span>
          </span>
          <IconChevronRight size={16} className="capture-chevron" />
        </button>
        <button type="button" className="capture-action" onClick={() => inputRef.current?.click()}>
          <span className="capture-icon capture-icon-neutral">
            <IconUpload size={18} />
          </span>
          <span className="capture-copy">
            <strong>{t('Transcribe files')}</strong>
            <span>{t('Drop audio or video files here')}</span>
          </span>
          <IconChevronRight size={16} className="capture-chevron" />
        </button>
        <button type="button" className="capture-action" onClick={() => navigate('/projects')}>
          <span className="capture-icon capture-icon-neutral">
            <IconFolder size={18} />
          </span>
          <span className="capture-copy">
            <strong>{t('Projects')}</strong>
            <span>
              {rows.length} {t('projects')} · {totalWords} {t('words')}
            </span>
          </span>
          <IconChevronRight size={16} className="capture-chevron" />
        </button>
        <input
          ref={inputRef}
          type="file"
          multiple
          accept="audio/*,video/*,.mkv,.avi,.m4a,.flac,.ogg,.opus,.wav,.mp3,.mp4,.mov,.webm,.ts,.mpeg,.mpg,.m4v"
          className="sr-only"
          tabIndex={-1}
          aria-hidden="true"
          onChange={(e) => {
            if (e.target.files?.length) addFiles(e.target.files);
            e.target.value = '';
          }}
        />
      </section>

      <div className="home-grid">
        <section className="card recent-card" aria-labelledby="recent-title">
          <div className="card-head">
            <h2 id="recent-title" className="card-title">
              <IconFolder size={15} />
              {t('Recent projects')}
            </h2>
            {rows.length > 0 && (
              <a href="#/projects" className="btn btn-ghost btn-sm">
                {t('View all')}
                <IconChevronRight size={14} className="icon-dir" />
              </a>
            )}
          </div>
          {!loaded ? (
            <div className="grid gap-3 p-5">
              <div className="skeleton h-16" />
              <div className="skeleton h-16" />
            </div>
          ) : recent.length === 0 ? (
            <div className="empty">
              <div className="empty-icon">
                <IconAudio size={20} />
              </div>
              <h3>{t('No projects yet')}</h3>
              <p style={{ maxWidth: '46ch' }}>{t('Your transcripts will appear here. Start with a live recording or drop a file.')}</p>
              <div className="mt-2 flex flex-wrap justify-center gap-2">
                <Button variant="primary" size="sm" onClick={() => navigate('/live')}>
                  <IconMic size={14} />
                  {t('Record live')}
                </Button>
                <Button size="sm" onClick={() => navigate('/audio')}>
                  <IconUpload size={14} />
                  {t('Transcribe files')}
                </Button>
              </div>
            </div>
          ) : (
            <div className="project-grid home-projects">
              {recent.map((p) => (
                <ProjectCard key={p.id} p={p} />
              ))}
            </div>
          )}
        </section>

        <aside className="home-side">
          <section className="card status-card" aria-labelledby="status-title">
            <div className="card-head">
              <h2 id="status-title" className="card-title">
                <IconCube size={15} />
                {t('System status')}
              </h2>
              <span className={`badge ${persistent ? 'badge-good' : 'badge-warn'}`}>
                <span className="dot" />
                {persistent ? t('Granted') : t('Best-effort')}
              </span>
            </div>
            <dl className="status-list">
              <div className="kv">
                <dt>{t('Engine')}</dt>
                <dd>
                  TinyASR · {t('API')} {UPSTREAM.apiVersion} · {wasm.wasm ? (wasm.relaxedSimd ? t('relaxed SIMD') : t('SIMD')) : t('Unavailable')}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Threads in use')}</dt>
                <dd>
                  {typeof globalThis.crossOriginIsolated !== 'undefined' && globalThis.crossOriginIsolated
                    ? `${Math.min(4, Math.max(1, navigator.hardwareConcurrency || 1))} ${t('threads')}`
                    : t('single thread')}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Installed language packs')}</dt>
                <dd>{offlinePacks.length}</dd>
              </div>
              <div className="kv">
                <dt>{t('Browser storage')}</dt>
                <dd>
                  {storage?.supported ? `${formatBytes(storage.usage)} / ${formatBytes(storage.quota)}` : t('Unknown')}
                  {installedModelsBytes > 0 ? ` · ${t('packs')}: ${formatBytes(installedModelsBytes)}` : ''}
                </dd>
              </div>
              <div className="kv">
                <dt>{t('Persistent storage')}</dt>
                <dd>
                  {persistent ? (
                    <span className="inline-flex items-center gap-1.5" style={{ color: 'var(--good)' }}>
                      <span className="dot" /> {t('Granted')}
                    </span>
                  ) : (
                    <span className="inline-flex items-center gap-1.5" style={{ color: 'var(--warn)' }}>
                      <IconAlert size={13} /> {t('Best-effort')}
                    </span>
                  )}
                </dd>
              </div>
            </dl>
            {!persistent && (
              <div className="status-note">
                <div className="callout callout-warn text-[12.5px]">
                  <IconAlert size={15} />
                  <span>{t('Best-effort — the browser may evict stored models and projects when disk space runs low. Keep exports or install the app for better retention.')}</span>
                </div>
              </div>
            )}
          </section>

          <a href="#/models" className="card utility-link">
            <span className="utility-icon">
              <IconCube size={16} />
            </span>
            <span className="utility-copy">
              <strong>
                {offlinePacks.length > 0 ? `${offlinePacks.length} ${t('language packs ready')}` : t('Install a language pack')}
              </strong>
              <span>
                {offlinePacks.length > 0
                  ? offlinePacks
                      .slice(0, 3)
                      .map((m) => m.langs.slice(0, 3).map((l) => languageName(l.code, settings.uiLang)).join(', '))
                      .join(' · ')
                  : t('Bundled packs cover Persian, English, Russian and Ukrainian. Install more from Models.')}
              </span>
            </span>
            <IconChevronRight size={15} className="icon-dir utility-chevron" />
          </a>
          <a href="#/settings?s=diagnostics" className="card utility-link">
            <span className="utility-icon">
              <IconSettings size={16} />
            </span>
            <span className="utility-copy">
              <strong>
                {t('Engine info')}: {UPSTREAM.commit.slice(0, 7)}
              </strong>
              <span>{t('Capability report, event log and diagnostic copy for bug reports.')}</span>
            </span>
            <IconChevronRight size={15} className="icon-dir utility-chevron" />
          </a>
        </aside>
      </div>

      <footer className="home-foot">
        <span className="inline-flex items-center gap-2">
          <IconLock size={13} />
          {t('Audio is decoded and recognized inside this tab. There is no upload, no account and no API key.')}
        </span>
      </footer>
    </div>
  );
}
