// Home: hero, quick actions, capability snapshot, installed packs, storage and recent projects.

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
  IconShield,
  IconSparkles,
  IconUpload,
  IconWave,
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
    <div className="page">
      <section className="hero" aria-labelledby="hero-title">
        <div className="eyebrow flex items-center gap-2" style={{ marginBottom: 12 }}>
          <span className="badge badge-accent">
            <IconSparkles size={12} /> TinyASR · WebAssembly
          </span>
          <span className="badge">
            <span className="dot" style={{ color: 'var(--good)' }} />
            {online ? t('100% on-device') : t('Offline')}
          </span>
        </div>
        <h1 id="hero-title">{t('Speech to text, entirely in your browser.')}</h1>
        <p className="lead">
          {t(
            "Goftar Studio runs Telegram's TinyASR speech engine locally with WebAssembly. Your audio, video and transcripts never touch a server — there is no server.",
          )}
        </p>
        <div className="hero-actions">
          <Button variant="record" size="lg" onClick={() => navigate('/live')}>
            <IconMic size={18} />
            {t('Start recording')}
          </Button>
          <Button variant="secondary" size="lg" onClick={() => inputRef.current?.click()}>
            <IconUpload size={17} />
            {t('Choose files')}
          </Button>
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
        </div>
      </section>

      <div className="mt-5 grid gap-3.5 sm:grid-cols-3">
        <div className="feature-card">
          <div className="feature-icon">
            <IconLock size={17} />
          </div>
          <h2 style={{ fontSize: 14.5 }}>{t('Private by construction')}</h2>
          <p className="mt-1.5 text-sm" style={{ color: 'var(--muted)', lineHeight: 1.6 }}>
            {t('Audio is decoded and recognized inside this tab. There is no upload, no account and no API key.')}
          </p>
        </div>
        <div className="feature-card">
          <div className="feature-icon" style={{ background: 'var(--good-soft)', color: 'var(--good)' }}>
            <IconWave size={17} />
          </div>
          <h2 style={{ fontSize: 14.5 }}>{t('Works offline')}</h2>
          <p className="mt-1.5 text-sm" style={{ color: 'var(--muted)', lineHeight: 1.6 }}>
            {t('The app shell, engine and installed language packs are cached on your device, so transcription keeps working with the network off.')}
          </p>
        </div>
        <div className="feature-card">
          <div className="feature-icon" style={{ background: 'var(--warn-soft)', color: 'var(--warn)' }}>
            <IconShield size={17} />
          </div>
          <h2 style={{ fontSize: 14.5 }}>{t('You stay in control')}</h2>
          <p className="mt-1.5 text-sm" style={{ color: 'var(--muted)', lineHeight: 1.6 }}>
            {t("Projects live in this browser's storage and can be exported or deleted at any time.")}
          </p>
        </div>
      </div>

      <div className="mt-6 grid gap-4 lg:grid-cols-[minmax(0,1.35fr)_minmax(0,1fr)]">
        <section className="card" aria-labelledby="recent-title">
          <div className="card-head">
            <h2 id="recent-title" className="card-title">
              <IconFolder size={16} />
              {t('Recent projects')}
            </h2>
            {rows.length > 0 && (
              <a href="#/projects" className="btn btn-ghost btn-sm">
                {t('View all')}
                <IconChevronRight size={14} />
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
            <div className="project-grid" style={{ padding: 14 }}>
              {recent.map((p) => (
                <ProjectCard key={p.id} p={p} />
              ))}
            </div>
          )}
        </section>

        <section className="card" aria-labelledby="status-title">
          <div className="card-head">
            <h2 id="status-title" className="card-title">
              <IconCube size={16} />
              {t('System status')}
            </h2>
          </div>
          <dl className="px-5 py-3" style={{ margin: 0 }}>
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
              <dt>{t('Projects')}</dt>
              <dd>
                {rows.length} · {totalWords} {t('words')}
              </dd>
            </div>
            <div className="kv">
              <dt>{t('Browser storage')}</dt>
              <dd>
                {storage?.supported
                  ? `${formatBytes(storage.usage)} / ${formatBytes(storage.quota)}`
                  : t('Unknown')}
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
            <div className="px-5 pb-5">
              <div className="callout callout-warn text-[12.5px]">
                <IconAlert size={15} />
                <span>{t('Best-effort — the browser may evict stored models and projects when disk space runs low. Keep exports or install the app for better retention.')}</span>
              </div>
            </div>
          )}
        </section>
      </div>

      <section className="mt-6 grid gap-4 md:grid-cols-2" aria-label={t('Why local')}>
        <a href="#/models" className="card card-pad transition hover:shadow-md" style={{ display: 'block' }}>
          <div className="flex items-center justify-between gap-3">
            <div>
              <div className="eyebrow">{t('Models')}</div>
              <div style={{ fontWeight: 650, marginTop: 3 }}>
                {offlinePacks.length > 0
                  ? `${offlinePacks.length} ${t('language packs ready')}`
                  : t('Install a language pack')}
              </div>
              <div className="text-sm mt-1" style={{ color: 'var(--muted)' }}>
                {offlinePacks.length > 0
                  ? offlinePacks
                      .slice(0, 5)
                      .map((m) => m.langs.slice(0, 3).map((l) => languageName(l.code, settings.uiLang)).join(', '))
                      .join(' · ')
                  : t('Bundled packs cover Persian, English, Russian and Ukrainian. Install more from Models.')}
              </div>
            </div>
            <span className="btn btn-secondary btn-sm">
              {t('Manage models')}
              <IconChevronRight size={14} />
            </span>
          </div>
        </a>
        <a href="#/settings?s=diagnostics" className="card card-pad transition hover:shadow-md" style={{ display: 'block' }}>
          <div className="flex items-center justify-between gap-3">
            <div>
              <div className="eyebrow">{t('Engine')}</div>
              <div style={{ fontWeight: 650, marginTop: 3 }}>
                {t('Engine info')}: {UPSTREAM.commit.slice(0, 7)}
              </div>
              <div className="text-sm mt-1" style={{ color: 'var(--muted)' }}>
                {t('Capability report, event log and diagnostic copy for bug reports.')}
              </div>
            </div>
            <span className="btn btn-secondary btn-sm">
              {t('Diagnostics')}
              <IconChevronRight size={14} />
            </span>
          </div>
        </a>
      </section>
    </div>
  );
}
