// Settings page: appearance, Persian text, editor, transcription defaults, subtitles, performance, storage,
// diagnostics (capability report + event log) and about.

import { useEffect, useMemo, useState, useSyncExternalStore } from 'react';
import { useT } from '../lib/i18n';
import { useSettings, setSettings, resetSettings, getSettings } from '../lib/settings';
import { navigate } from '../lib/router';
import {
  detectCapabilities,
  formatDiagnosticsReport,
  getLogs,
  subscribeLogs,
  type Capabilities,
} from '../lib/diagnostics';
import { asrService } from '../lib/asr/service';
import { batchController } from '../lib/asr/batch';
import { liveController } from '../lib/asr/live';
import { UPSTREAM } from '../lib/models/catalog';
import {
  BUNDLED_PREVIEW_MODELS,
  deleteModel,
  estimateStorage,
  listInstalledModels,
  requestPersistentStorage,
  type StorageEstimate,
} from '../lib/models/store';
import { clearMediaOpfs, deleteAllProjects, mediaOpfsUsage } from '../lib/projects/store';
import { refreshInstalledModels, refreshProjects, useInstalledModels } from '../lib/hooks';
import { formatBytes } from '../lib/util';
import type { ExportFormat, QualityMode } from '../lib/types';
import { toast } from '../components/Toasts';
import { CopyButton } from '../components/ui';
import { Button, ConfirmDialog, Segmented, Switch } from '../components/ui';
import {
  IconAlert,
  IconCpu,
  IconFileText,
  IconLanguages,
  IconLock,
  IconRefresh,
  IconTrash,
} from '../components/Icons';

type SectionKey =
  | 'appearance'
  | 'text'
  | 'editor'
  | 'transcription'
  | 'subtitles'
  | 'performance'
  | 'storage'
  | 'diagnostics'
  | 'about';

const SECTIONS: Array<{ key: SectionKey; label: string }> = [
  { key: 'appearance', label: 'Appearance' },
  { key: 'text', label: 'Persian text' },
  { key: 'editor', label: 'Transcript editor' },
  { key: 'transcription', label: 'Transcription' },
  { key: 'subtitles', label: 'Subtitles' },
  { key: 'performance', label: 'Performance' },
  { key: 'storage', label: 'Storage & data' },
  { key: 'diagnostics', label: 'Diagnostics' },
  { key: 'about', label: 'About' },
];

const APP_VERSION = '2.0.0';

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

export function SettingsPage({ section }: { section?: string }) {
  const t = useT();
  const settings = useSettings();
  const installed = useInstalledModels();
  const active = SECTIONS.some((s) => s.key === section) ? (section as SectionKey) : 'appearance';

  const go = (key: SectionKey) => navigate(`/settings?s=${key}`);

  return (
    <div className="page settings-page" style={{ maxWidth: 1080 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Settings')}</div>
          <h1 className="page-title">{t('Settings')}</h1>
          <p className="page-sub">{t('Everything is stored in this browser and applies immediately unless noted.')}</p>
        </div>
      </div>

      <div className="settings-grid">
        <nav className="settings-nav" aria-label={t('Settings')}>
          {SECTIONS.map((s) => (
            <a
              key={s.key}
              href={`#/settings?s=${s.key}`}
              className={`nav-item${active === s.key ? '' : ' opacity-70'}`}
              aria-current={active === s.key ? 'page' : undefined}
              onClick={(e) => {
                e.preventDefault();
                go(s.key);
              }}
            >
              <span>{t(s.label)}</span>
            </a>
          ))}
        </nav>

        <div style={{ minWidth: 0 }}>
          {active === 'appearance' && (
            <section className="card card-pad settings-section" aria-labelledby="set-appearance">
              <h2 id="set-appearance" className="section-title">
                {t('Appearance')}
              </h2>
              <div className="settings-block">
                <div className="field-label">{t('Theme')}</div>
                <Segmented
                  ariaLabel={t('Theme')}
                  value={settings.theme}
                  onChange={(v) => setSettings({ theme: v })}
                  options={[
                    { value: 'system', label: t('System') },
                    { value: 'light', label: t('Light') },
                    { value: 'dark', label: t('Dark') },
                  ]}
                />
              </div>
              <div className="settings-block">
                <div className="field-label">{t('Interface language')}</div>
                <Segmented
                  ariaLabel={t('Interface language')}
                  value={settings.uiLang}
                  onChange={(v) => setSettings({ uiLang: v })}
                  options={[
                    { value: 'en', label: 'English' },
                    { value: 'fa', label: 'فارسی' },
                  ]}
                />
                <div className="field-hint">
                  {t('Switches the interface to Persian (right-to-left). Transcripts are never translated.')}
                </div>
              </div>
            </section>
          )}

          {active === 'text' && (
            <section className="card card-pad settings-section" aria-labelledby="set-text">
              <h2 id="set-text" className="section-title">
                {t('Persian text')}
              </h2>
              <div className="switch-row">
                <div>
                  <div className="sw-title">{t('Normalize Persian display')}</div>
                  <div className="sw-desc">
                    {t('Shows Arabic Yeh and Kaf as Persian ی and ک, and normalizes presentation forms. ZWNJ is kept. The original ASR text is preserved and exports can use either.')}
                  </div>
                </div>
                <Switch label={t('Normalize Persian display')} checked={settings.normalizePersianDisplay} onChange={(v) => setSettings({ normalizePersianDisplay: v })} />
              </div>
              <div className="switch-row">
                <div>
                  <div className="sw-title">{t('Persian digits')}</div>
                  <div className="sw-desc">{t('Displays numbers such as timestamps and counts with ۰۱۲۳۴۵۶۷۸۹. Cue times in SRT/VTT remain ASCII.')}</div>
                </div>
                <Switch label={t('Persian digits')} checked={settings.persianDigits} onChange={(v) => setSettings({ persianDigits: v })} />
              </div>
              <div className="callout mt-2 text-[12.5px]">
                <IconLanguages size={15} />
                <span>
                  {t('Normalization is display-only: the text TinyASR produced is kept as the “original” variant for exports and can be restored on any segment in the transcript editor.')}
                </span>
              </div>
            </section>
          )}

          {active === 'editor' && (
            <section className="card card-pad settings-section" aria-labelledby="set-editor">
              <h2 id="set-editor" className="section-title">
                {t('Transcript editor')}
              </h2>
              <div className="switch-row">
                <div>
                  <div className="sw-title">{t('Show timestamps')}</div>
                  <div className="sw-desc">{t('Shows start and end times on every paragraph in the transcript editor.')}</div>
                </div>
                <Switch label={t('Show timestamps')} checked={settings.showTimestamps} onChange={(v) => setSettings({ showTimestamps: v })} />
              </div>
              <div className="settings-block">
                <label className="field-label" htmlFor="editor-font-size">
                  {t('Editor font size')} · {settings.editorFontSize}px
                </label>
                <input
                  id="editor-font-size"
                  type="range"
                  min={13}
                  max={24}
                  step={1}
                  value={settings.editorFontSize}
                  onChange={(e) => setSettings({ editorFontSize: Number(e.target.value) })}
                  style={{ maxWidth: 320 }}
                />
                <div className="field-hint">{t('Applies to the transcript and subtitle editors.')}</div>
              </div>
            </section>
          )}

          {active === 'transcription' && (
            <section className="card card-pad settings-section" aria-labelledby="set-transcription">
              <h2 id="set-transcription" className="section-title">
                {t('Transcription defaults')}
              </h2>
              <div className="settings-block">
                <div className="field-label">{t('Quality mode')}</div>
                <Segmented
                  ariaLabel={t('Quality mode')}
                  value={settings.quality}
                  onChange={(v) => setSettings({ quality: v as QualityMode })}
                  options={[
                    { value: 'fast', label: t('Fast (beam 1)') },
                    { value: 'balanced', label: t('Balanced (beam 2)') },
                    { value: 'accurate', label: t('Accurate (beam 4)') },
                  ]}
                />
                <div className="field-hint">
                  {t('Higher beams are more accurate but slower. Beam 4 also applies TinyASR’s paragraph model.')}
                </div>
              </div>
              <div className="switch-row">
                <div>
                  <div className="sw-title">{t('Auto-detect language')}</div>
                  <div className="sw-desc">{t('Uses TinyLID to choose the language and model. Turn off to always pick a language manually.')}</div>
                </div>
                <Switch label={t('Auto-detect language')} checked={settings.autoDetectLanguage} onChange={(v) => setSettings({ autoDetectLanguage: v })} />
              </div>
              <div className="switch-row">
                <div>
                  <div className="sw-title">{t('Second pass when I stop (better accuracy)')}</div>
                  <div className="sw-desc">{t('Second pass re-reads the recording with the accurate setting. Your edits are never overwritten.')}</div>
                </div>
                <Switch label={t('Second pass when I stop (better accuracy)')} checked={settings.liveRefine} onChange={(v) => setSettings({ liveRefine: v })} />
              </div>
            </section>
          )}

          {active === 'subtitles' && (
            <section className="card card-pad settings-section" aria-labelledby="set-subtitles">
              <h2 id="set-subtitles" className="section-title">
                {t('Subtitles')}
              </h2>
              <p className="text-sm" style={{ color: 'var(--muted)', margin: '0 0 12px' }}>
                {t('Default cue settings for new projects. Each project can override them in the subtitle editor.')}
              </p>
              <div className="grid gap-3 sm:grid-cols-2" style={{ maxWidth: 560 }}>
                <div>
                  <label className="field-label" htmlFor="cue-max-chars">
                    {t('Max characters per line')}
                  </label>
                  <input
                    id="cue-max-chars"
                    className="input"
                    type="number"
                    min={12}
                    max={90}
                    value={settings.cue.maxChars}
                    onChange={(e) => {
                      const v = Number(e.target.value);
                      if (Number.isFinite(v)) setSettings({ cue: { ...settings.cue, maxChars: Math.max(12, Math.min(90, Math.round(v))) } });
                    }}
                  />
                </div>
                <div>
                  <label className="field-label" htmlFor="cue-max-lines">
                    {t('Max lines')}
                  </label>
                  <select
                    id="cue-max-lines"
                    className="select"
                    value={settings.cue.maxLines}
                    onChange={(e) => setSettings({ cue: { ...settings.cue, maxLines: Number(e.target.value) === 1 ? 1 : 2 } })}
                  >
                    <option value={1}>1</option>
                    <option value={2}>2</option>
                  </select>
                </div>
                <div>
                  <label className="field-label" htmlFor="cue-max-dur">
                    {t('Max duration (s)')}
                  </label>
                  <input
                    id="cue-max-dur"
                    className="input"
                    type="number"
                    min={1}
                    max={20}
                    step={0.5}
                    value={settings.cue.maxDuration}
                    onChange={(e) => {
                      const v = Number(e.target.value);
                      if (Number.isFinite(v)) setSettings({ cue: { ...settings.cue, maxDuration: Math.max(1, Math.min(20, v)) } });
                    }}
                  />
                </div>
                <div>
                  <label className="field-label" htmlFor="cue-min-dur">
                    {t('Min duration (s)')}
                  </label>
                  <input
                    id="cue-min-dur"
                    className="input"
                    type="number"
                    min={0.2}
                    max={5}
                    step={0.1}
                    value={settings.cue.minDuration}
                    onChange={(e) => {
                      const v = Number(e.target.value);
                      if (Number.isFinite(v)) setSettings({ cue: { ...settings.cue, minDuration: Math.max(0.2, Math.min(5, v)) } });
                    }}
                  />
                </div>
                <div>
                  <label className="field-label" htmlFor="cue-hold">
                    {t('Reading hold (s)')}
                  </label>
                  <input
                    id="cue-hold"
                    className="input"
                    type="number"
                    min={0}
                    max={3}
                    step={0.05}
                    value={settings.cue.hold}
                    onChange={(e) => {
                      const v = Number(e.target.value);
                      if (Number.isFinite(v)) setSettings({ cue: { ...settings.cue, hold: Math.max(0, Math.min(3, v)) } });
                    }}
                  />
                </div>
                <div>
                  <label className="field-label" htmlFor="last-export">
                    {t('Preferred subtitle format')}
                  </label>
                  <select
                    id="last-export"
                    className="select"
                    value={settings.lastExportFormat}
                    onChange={(e) => setSettings({ lastExportFormat: e.target.value as ExportFormat })}
                  >
                    <option value="srt">SRT</option>
                    <option value="vtt">WebVTT</option>
                    <option value="sbv">SBV</option>
                  </select>
                </div>
              </div>
            </section>
          )}

          {active === 'performance' && (
            <PerformanceSection />
          )}

          {active === 'storage' && (
            <StorageSection installedCount={installed.length} />
          )}

          {active === 'diagnostics' && <DiagnosticsSection />}

          {active === 'about' && (
            <AboutSection />
          )}
        </div>
      </div>
    </div>
  );
}

function PerformanceSection() {
  const t = useT();
  const settings = useSettings();
  const [restarting, setRestarting] = useState(false);
  const liveBusy = ['starting', 'listening', 'paused', 'stopping', 'refining'].includes(liveController.getState().status);
  const jobsBusy = batchController.getJobs().some((j) => j.status === 'queued' || j.status === 'running');

  const restart = async () => {
    if (liveBusy || jobsBusy) {
      toast(t('Finish or cancel running transcription jobs before restarting the engine.'), 'warn');
      return;
    }
    setRestarting(true);
    try {
      asrService.engine?.terminate();
      asrService.lid?.terminate();
      asrService.engine = null;
      asrService.lid = null;
      const { engine } = await asrService.ensureReady(getSettings());
      toast(t('Engine restarted.'), 'success');
      void engine;
    } catch (err) {
      toast(t('The engine could not be started') + ': ' + errMsg(err), 'error');
    } finally {
      setRestarting(false);
    }
  };

  const simulated = useMemo(() => {
    const cores = Math.max(1, navigator.hardwareConcurrency || 1);
    const coi = typeof globalThis.crossOriginIsolated !== 'undefined' && globalThis.crossOriginIsolated;
    const threads = settings.useThreads && coi && typeof SharedArrayBuffer !== 'undefined' ? Math.min(4, cores) : 1;
    return { cores, coi, threads };
  }, [settings.useThreads]);

  return (
    <section className="card card-pad settings-section" aria-labelledby="set-performance">
      <h2 id="set-performance" className="section-title">
        {t('Performance')}
      </h2>
      <div className="switch-row">
        <div>
          <div className="sw-title">{t('Multi-threaded WASM')}</div>
          <div className="sw-desc">
            {t('Uses up to 4 worker threads when the page is cross-origin isolated (SharedArrayBuffer available). Automatically falls back to a single thread.')}
          </div>
        </div>
        <Switch label={t('Multi-threaded WASM')} checked={settings.useThreads} onChange={(v) => setSettings({ useThreads: v })} />
      </div>
      <div className="switch-row">
        <div>
          <div className="sw-title">{t('Relaxed SIMD')}</div>
          <div className="sw-desc">{t('Prefers the relaxed-SIMD WASM build when the browser supports it. Automatically falls back to plain SIMD.')}</div>
        </div>
        <Switch label={t('Relaxed SIMD')} checked={settings.useRelaxedSimd} onChange={(v) => setSettings({ useRelaxedSimd: v })} />
      </div>
      <div className="settings-block">
        <label className="field-label" htmlFor="max-loaded">
          {t('Loaded models kept in memory')}
        </label>
        <select
          id="max-loaded"
          className="select"
          style={{ maxWidth: 200 }}
          value={settings.maxLoadedModels}
          onChange={(e) => setSettings({ maxLoadedModels: Number(e.target.value) })}
        >
          <option value={1}>1</option>
          <option value={2}>2</option>
          <option value={3}>3</option>
          <option value={4}>4</option>
        </select>
        <div className="field-hint">{t('Least-recently-used models are unloaded when the limit is reached. Models are read from local storage on demand.')}</div>
      </div>
      <div className="callout text-[12.5px]">
        <IconCpu size={15} />
        <span>
          {t('Current plan')}: {simulated.cores} {t('cores')} · {simulated.threads} {t('threads')} ·{' '}
          {simulated.coi ? t('cross-origin isolated') : t('not cross-origin isolated')}
        </span>
      </div>
      <div className="mt-3 flex flex-wrap items-center gap-2">
        <Button variant="secondary" onClick={() => void restart()} loading={restarting}>
          <IconRefresh size={14} />
          {t('Apply & restart engine')}
        </Button>
        <span className="text-xs" style={{ color: 'var(--muted)' }}>
          {t('Loaded models are dropped and reloaded from local storage on the next transcription.')}
        </span>
      </div>
    </section>
  );
}

function StorageSection({ installedCount }: { installedCount: number }) {
  const t = useT();
  const settings = useSettings();
  const [storage, setStorage] = useState<StorageEstimate | null>(null);
  const [opfs, setOpfs] = useState<{ files: number; bytes: number } | null>(null);
  const [confirm, setConfirm] = useState<null | 'projects' | 'models' | 'media' | 'all'>(null);
  const [busy, setBusy] = useState(false);

  const refresh = async () => {
    const [est, usage] = await Promise.all([estimateStorage(), mediaOpfsUsage().catch(() => ({ files: 0, bytes: 0 }))]);
    setStorage(est);
    setOpfs(usage);
  };
  useEffect(() => {
    void refresh();
  }, [installedCount]);

  const run = async (what: 'projects' | 'models' | 'media' | 'all') => {
    setConfirm(null);
    setBusy(true);
    try {
      if (what === 'projects' || what === 'all') {
        await deleteAllProjects();
        await clearMediaOpfs();
        await refreshProjects();
      }
      if (what === 'media') {
        // Remove files referenced by projects by clearing the whole media store.
        await clearMediaOpfs();
        await refreshProjects();
      }
      if (what === 'models' || what === 'all') {
        for (const m of await listInstalledModels()) await deleteModel(m.id);
        await refreshInstalledModels();
      }
      await refresh();
      toast(t('Local data cleared.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="card card-pad settings-section" aria-labelledby="set-storage">
      <h2 id="set-storage" className="section-title">
        {t('Storage & data')}
      </h2>
      <dl style={{ margin: 0 }}>
        <div className="kv">
          <dt>{t('Browser storage')}</dt>
          <dd>
            {storage?.supported ? `${formatBytes(storage.usage)} / ${formatBytes(storage.quota)} (${t('used of quota')})` : t('Unknown')}
          </dd>
        </div>
        <div className="kv">
          <dt>{t('Persistent storage')}</dt>
          <dd>
            {storage?.persisted === true ? (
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
        <div className="kv">
          <dt>{t('Stored media (OPFS)')}</dt>
          <dd>
            {opfs ? `${opfs.files} ${t('files')} · ${formatBytes(opfs.bytes)}` : '—'}
          </dd>
        </div>
        <div className="kv">
          <dt>{t('Installed models')}</dt>
          <dd>
            {installedCount} · {BUNDLED_PREVIEW_MODELS.length} {t('bundled preview packs')}
          </dd>
        </div>
      </dl>

      {storage?.persisted !== true && (
        <div className="callout callout-warn mt-2 text-[12.5px]">
          <IconAlert size={15} />
          <span>
            {t('Best-effort storage: the browser may evict stored models and projects when disk space runs low. Keep exports or install the app for better retention.')}{' '}
            <button
              type="button"
              className="underline"
              onClick={async () => {
                const ok = await requestPersistentStorage();
                await refresh();
                toast(ok ? t('Persistent storage granted.') : t('The browser did not grant persistent storage.'), ok ? 'success' : 'warn');
              }}
            >
              {t('Request persistent storage')}
            </button>
          </span>
        </div>
      )}

      <div className="switch-row">
        <div>
          <div className="sw-title">{t('Save source media for playback')}</div>
          <div className="sw-desc">{t('Stores the original audio/video file in the browser’s private file system (OPFS) so the player keeps working after reloads.')}</div>
        </div>
        <Switch label={t('Save source media for playback')} checked={settings.keepSourceMedia} onChange={(v) => setSettings({ keepSourceMedia: v })} />
      </div>
      <div className="settings-block">
        <label className="field-label" htmlFor="keep-media-max">
          {t('Do not store media larger than')} ({t('MB')})
        </label>
        <input
          id="keep-media-max"
          className="input"
          style={{ maxWidth: 200 }}
          type="number"
          min={10}
          max={4096}
          step={10}
          value={settings.keepMediaMaxMb}
          onChange={(e) => {
            const v = Number(e.target.value);
            if (Number.isFinite(v)) setSettings({ keepMediaMaxMb: Math.max(10, Math.min(4096, Math.round(v))) });
          }}
        />
        <div className="field-hint">{t('Transcripts are still saved for larger files; only the media is played from the original file during the session.')}</div>
      </div>

      <div className="mt-4 grid gap-2 sm:grid-cols-2">
        <Button variant="secondary" onClick={() => setConfirm('media')} disabled={busy}>
          <IconTrash size={14} />
          {t('Clear stored media')}
        </Button>
        <Button variant="secondary" onClick={() => setConfirm('projects')} disabled={busy}>
          <IconTrash size={14} />
          {t('Delete all projects')}
        </Button>
        <Button variant="secondary" onClick={() => setConfirm('models')} disabled={busy || installedCount === 0}>
          <IconTrash size={14} />
          {t('Remove all installed models')}
        </Button>
        <Button variant="danger" onClick={() => setConfirm('all')} disabled={busy}>
          <IconTrash size={14} />
          {t('Clear all local data')}
        </Button>
      </div>

      <ConfirmDialog
        open={confirm !== null}
        title={
          confirm === 'projects'
            ? t('Delete all projects?')
            : confirm === 'models'
              ? t('Remove all installed models?')
              : confirm === 'media'
                ? t('Clear stored media?')
                : t('Clear all local data?')
        }
        body={
          confirm === 'projects'
            ? t('All projects, transcripts and stored media in this browser will be removed. Installed models are kept. This cannot be undone.')
            : confirm === 'models'
              ? t('Every downloaded language pack will be removed. Bundled preview packs remain available. Transcripts are kept.')
              : confirm === 'media'
                ? t('Stored audio and video files used for playback are removed. Transcripts and models are kept.')
                : t('Projects, transcripts, stored media and installed models are removed from this browser. Settings are kept. This cannot be undone.')
        }
        confirmLabel={t('Delete')}
        danger
        onCancel={() => setConfirm(null)}
        onConfirm={() => void run(confirm ?? 'media')}
      />
    </section>
  );
}

function DiagnosticsSection() {
  const t = useT();
  const settings = useSettings();
  const logs = useSyncExternalStore(subscribeLogs, getLogs, getLogs);
  const [caps, setCaps] = useState<Capabilities | null>(null);
  const [detecting, setDetecting] = useState(false);
  const [showLogs, setShowLogs] = useState(false);

  const detect = async () => {
    setDetecting(true);
    try {
      const c = await detectCapabilities();
      setCaps(c);
    } finally {
      setDetecting(false);
    }
  };

  useEffect(() => {
    void detect();
  }, []);

  const buildReport = async () => {
    const c = caps ?? (await detectCapabilities());
    const text = formatDiagnosticsReport({
      engine: asrService.engineInfo() ? JSON.stringify(asrService.engineInfo()) : undefined,
      appVersion: APP_VERSION,
      upstreamCommit: UPSTREAM.commit,
      caps: c,
    });
    return text;
  };

  const rows: Array<[string, string]> = caps
    ? [
        ['WebAssembly', caps.wasm ? 'yes' : 'no'],
        ['WASM SIMD', caps.wasmSimd ? 'yes' : 'no'],
        ['Relaxed SIMD', caps.wasmRelaxedSimd ? 'yes' : 'no'],
        ['WASM threads (SharedArrayBuffer)', caps.wasmThreads && caps.sharedArrayBuffer ? 'yes' : 'no'],
        ['Cross-origin isolated', caps.crossOriginIsolated ? 'yes' : 'no'],
        ['Threads used', caps.threads === null ? 'single thread' : String(caps.threads)],
        ['CPU cores', String(caps.hardwareConcurrency)],
        ['Device memory', caps.deviceMemory ? `${caps.deviceMemory} GB (approx.)` : 'not exposed'],
        ['Web Audio', caps.webAudio ? 'yes' : 'no'],
        ['AudioWorklet', caps.audioWorklet ? 'yes' : 'no'],
        ['MediaRecorder', caps.mediaRecorder ? 'yes' : 'no'],
        ['IndexedDB', caps.indexedDb ? 'yes' : 'no'],
        ['OPFS', caps.opfs ? 'yes' : 'no'],
        ['Cache Storage', caps.cacheStorage ? 'yes' : 'no'],
        ['Service Worker', caps.serviceWorker ? (caps.serviceWorkerControlled ? 'yes (controlling)' : 'yes (not yet controlling)') : 'no'],
        ['DecompressionStream', caps.decompressionStream ? 'yes' : 'no'],
        ['Storage usage', caps.quota > 0 ? `${formatBytes(caps.usage)} / ${formatBytes(caps.quota)}` : 'unknown'],
        ['Persistent storage', caps.persisted === true ? 'granted' : caps.persisted === false ? 'best-effort' : 'unknown'],
        ['Online', caps.online ? 'yes' : 'no'],
        ['Origin', caps.origin],
        ['User agent', caps.userAgent],
      ]
    : [];

  const engine = asrService.engineInfo();
  const liveBusy = ['starting', 'listening', 'paused', 'stopping', 'refining'].includes(liveController.getState().status);

  return (
    <section className="card card-pad settings-section" aria-labelledby="set-diagnostics">
      <h2 id="set-diagnostics" className="section-title">
        {t('Diagnostics')}
      </h2>
      <p className="text-sm" style={{ color: 'var(--muted)', margin: '0 0 12px' }}>
        {t('Capability report, event log and diagnostic copy for bug reports.')}
      </p>

      <div className="flex flex-wrap items-center gap-2">
        <Button variant="secondary" size="sm" onClick={() => void detect()} loading={detecting}>
          <IconRefresh size={13} />
          {t('Re-run checks')}
        </Button>
        <CopyButton text={buildReport} label={t('Copy diagnostics')} />
        <Button variant="ghost" size="sm" onClick={() => setShowLogs((v) => !v)}>
          <IconFileText size={13} />
          {t('Event log')} ({logs.length})
        </Button>
      </div>

      <div className="table-wrap mt-3">
        <table className="table">
          <tbody>
            <tr>
              <th scope="row">{t('Engine')}</th>
              <td>
                {engine
                  ? `TinyASR API ${engine.apiVersion} · ${engine.multiThreaded ? t('multi-threaded') : t('single thread')} (${engine.threads} ${t('threads')}) · ${engine.relaxed ? t('relaxed SIMD') : t('SIMD')}`
                  : liveBusy
                    ? t('Engine is initializing…')
                    : t('Not started yet. It starts on the first transcription.')}
              </td>
            </tr>
            {rows.map(([k, v]) => (
              <tr key={k}>
                <th scope="row">{t(k)}</th>
                <td className="mono" style={{ fontSize: 12, overflowWrap: 'anywhere' }}>
                  {k === 'Threads used' || k === 'CPU cores' || k === 'Device memory' || k === 'Storage usage' || k === 'Persistent storage' ? v : t(v)}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {showLogs && (
        <div className="logbox mt-3" role="log" aria-label={t('Event log')}>
          {logs.length === 0 ? (
            <div style={{ color: 'var(--muted)' }}>{t('No events yet.')}</div>
          ) : (
            logs
              .slice()
              .reverse()
              .map((l, i) => (
                <div key={`${l.t}-${i}`} data-level={l.level}>
                  <span style={{ color: 'var(--muted)' }}>{new Date(l.t).toLocaleTimeString()}</span> [{l.source}] {l.level !== 'info' ? `[${l.level}] ` : ''}
                  {l.message}
                </div>
              ))
          )}
        </div>
      )}

      <details className="mt-3">
        <summary className="cursor-pointer text-sm" style={{ color: 'var(--muted)' }}>
          {t('Engine information')}
        </summary>
        <pre className="logbox mt-2" style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
          {JSON.stringify(
            {
              app: { name: 'Goftar Studio', version: APP_VERSION },
              upstream: UPSTREAM,
              settings: {
                useThreads: settings.useThreads,
                useRelaxedSimd: settings.useRelaxedSimd,
                maxLoadedModels: settings.maxLoadedModels,
                quality: settings.quality,
                modelSourceMode: settings.modelSourceMode,
              },
              engine: engine ?? null,
            },
            null,
            2,
          )}
        </pre>
      </details>
    </section>
  );
}

function AboutSection() {
  const t = useT();
  const [resetOpen, setResetOpen] = useState(false);
  return (
    <section className="card card-pad settings-section" aria-labelledby="set-about">
      <h2 id="set-about" className="section-title">
        {t('About')}
      </h2>
      <dl style={{ margin: 0 }}>
        <div className="kv">
          <dt>{t('Application')}</dt>
          <dd>Goftar Studio · {t('Version')} {APP_VERSION}</dd>
        </div>
        <div className="kv">
          <dt>{t('Developer')}</dt>
          <dd>
            AmirMohammad Fallah ·{' '}
            <a href="mailto:a.m.fallah@aol.com" className="underline">
              a.m.fallah@aol.com
            </a>
          </dd>
        </div>
        <div className="kv">
          <dt>{t('Speech engine')}</dt>
          <dd>
            <a href={UPSTREAM.repo} target="_blank" rel="noreferrer" className="underline">
              dkaraush/tinyasr
            </a>{' '}
            <span className="mono text-xs">{UPSTREAM.commit.slice(0, 10)}</span> · TinyASR API {UPSTREAM.apiVersion} · {t('models from')}{' '}
            <a href={`https://huggingface.co/${UPSTREAM.hfRepo}`} target="_blank" rel="noreferrer" className="underline">
              {UPSTREAM.hfRepo}
            </a>
          </dd>
        </div>
        <div className="kv">
          <dt>{t('License')}</dt>
          <dd>
            GPL-3.0-or-later ·{' '}
            <a href="#/licenses" className="underline">
              {t('Licenses')}
            </a>{' '}
            ·{' '}
            <a href="#/privacy" className="underline">
              {t('Privacy')}
            </a>
          </dd>
        </div>
        <div className="kv">
          <dt>{t('Local processing')}</dt>
          <dd>{t('Audio is decoded and recognized inside this tab. There is no upload, no account and no API key.')}</dd>
        </div>
      </dl>
      <div className="mt-4 flex flex-wrap items-center gap-2">
        <Button variant="secondary" onClick={() => setResetOpen(true)}>
          <IconRefresh size={14} />
          {t('Reset settings')}
        </Button>
        <span className="text-xs inline-flex items-center gap-1.5" style={{ color: 'var(--muted)' }}>
          <IconLock size={13} /> {t('Settings apply immediately.')}
        </span>
      </div>
      <ConfirmDialog
        open={resetOpen}
        title={t('Reset settings?')}
        body={t('Appearance, defaults and preferences return to their original values. Projects and installed models are not affected.')}
        confirmLabel={t('Reset')}
        danger
        onCancel={() => setResetOpen(false)}
        onConfirm={() => {
          setResetOpen(false);
          resetSettings();
          toast(t('Settings reset.'), 'success');
        }}
      />
    </section>
  );
}
