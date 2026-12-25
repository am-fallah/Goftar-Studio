// Models page: catalog of TinyASR language packs, install / verify / remove, local file import, storage and sources.

import { useEffect, useMemo, useRef, useState } from 'react';
import { useT } from '../lib/i18n';
import { refreshInstalledModels, useBatchJobs, useInstalledModels, useLiveState, useOnline } from '../lib/hooks';
import { useSettings, setSettings } from '../lib/settings';
import {
  ASR_MODELS,
  ALL_LANGUAGES,
  languageName,
  UPSTREAM,
  type CatalogModel,
} from '../lib/models/catalog';
import {
  BUNDLED_PREVIEW_MODELS,
  deleteModel,
  estimateStorage,
  hasBundledCopy,
  installModel,
  installModelFromFile,
  listBackupMetas,
  modelSources,
  requestPersistentStorage,
  verifyInstalledModelState,
  type InstallProgress,
  type ModelMeta,
  type StorageEstimate,
} from '../lib/models/store';
import {
  checkForModelUpdates,
  evaluateModelUpdate,
  installModelUpdate,
  isTranscriptionActive,
  loadUpdateCache,
  restorePreviousModel,
  type ModelUpdateStatus,
  type UpdateCache,
} from '../lib/models/updates';
import { addLog } from '../lib/diagnostics';
import { formatBytes } from '../lib/util';
import { toast } from '../components/Toasts';
import { Button, ConfirmDialog, ProgressBar, Segmented, Switch } from '../components/ui';
import {
  IconAlert,
  IconCheck,
  IconDownload,
  IconRefresh,
  IconSearch,
  IconShield,
  IconTrash,
  IconUpload,
  IconX,
} from '../components/Icons';

type Filter = 'all' | 'installed' | 'bundled';
type InstallState = { progress: InstallProgress | null; error: string | null };

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

function languagesLabel(m: CatalogModel, uiLang: 'en' | 'fa'): string {
  return m.langs
    .slice(0, 6)
    .map((l) => languageName(l.code, uiLang))
    .join(', ') + (m.langs.length > 6 ? ` +${m.langs.length - 6}` : '');
}

export function ModelsPage() {
  const t = useT();
  const settings = useSettings();
  const installed = useInstalledModels();
  const [query, setQuery] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [installing, setInstalling] = useState<Record<string, InstallState>>({});
  const [updateCache, setUpdateCache] = useState<UpdateCache | null>(() => loadUpdateCache());
  const [checking, setChecking] = useState(false);
  const [checkError, setCheckError] = useState<string | null>(null);
  const [updatingAll, setUpdatingAll] = useState(false);
  const [backups, setBackups] = useState<ModelMeta[]>([]);
  const online = useOnline();
  const onlineRef = useRef(online);
  onlineRef.current = online;
  const jobs = useBatchJobs();
  const live = useLiveState();
  const transcriptionActive = isTranscriptionActive(live.status, jobs);
  const [uninstallTarget, setUninstallTarget] = useState<CatalogModel | null>(null);
  const [verifying, setVerifying] = useState<string | null>(null);
  const [storage, setStorage] = useState<StorageEstimate | null>(null);
  const [bundled, setBundled] = useState<Record<string, boolean>>(() =>
    Object.fromEntries(BUNDLED_PREVIEW_MODELS.map((id) => [id, true])),
  );
  const [importTarget, setImportTarget] = useState<CatalogModel | null>(null);
  const aborters = useRef<Record<string, AbortController>>({});
  const importRef = useRef<HTMLInputElement>(null);

  const installedMap = useMemo(() => new Map(installed.map((m) => [m.id, m])), [installed]);
  const backupIds = useMemo(() => new Set(backups.map((m) => m.id)), [backups]);

  const refreshStorage = () => {
    void estimateStorage().then(setStorage);
  };
  useEffect(() => {
    refreshStorage();
  }, [installed.length]);
  useEffect(() => {
    let alive = true;
    void listBackupMetas()
      .then((rows) => {
        if (alive) setBackups(rows);
      })
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [installed]);

  const updateStatuses = useMemo(() => {
    const out = new Map<string, ModelUpdateStatus>();
    for (const m of ASR_MODELS) {
      const meta = installedMap.get(m.id);
      if (meta) out.set(m.id, evaluateModelUpdate(m, meta, updateCache));
    }
    return out;
  }, [installedMap, updateCache]);
  const availableUpdates = ASR_MODELS.filter((m) => updateStatuses.get(m.id)?.state === 'update-available');
  const needsNewerApp = ASR_MODELS.filter((m) => updateStatuses.get(m.id)?.state === 'requires-app-update');

  // Probe which preview packs are actually available in the bundle (beyond the known list).
  useEffect(() => {
    let alive = true;
    (async () => {
      const out: Record<string, boolean> = {};
      for (const m of ASR_MODELS) {
        if (!BUNDLED_PREVIEW_MODELS.includes(m.id)) continue;
        out[m.id] = await hasBundledCopy(m);
      }
      if (alive) setBundled(out);
    })();
    return () => {
      alive = false;
    };
  }, []);

  const list = useMemo(() => {
    const q = query.trim().toLowerCase();
    const seen = new Set<string>();
    return ASR_MODELS.filter((m) => {
      if (filter === 'installed' && !installedMap.has(m.id)) return false;
      if (filter === 'bundled' && !bundled[m.id]) return false;
      if (!q) return true;
      if (m.nameEn.toLowerCase().includes(q) || m.id.toLowerCase().includes(q) || m.nameNative.toLowerCase().includes(q)) return true;
      return m.langs.some((l) => l.code.toLowerCase().includes(q) || l.en.toLowerCase().includes(q) || l.native.toLowerCase().includes(q) || languageName(l.code, settings.uiLang).toLowerCase().includes(q));
    }).filter((m) => {
      if (seen.has(m.id)) return false;
      seen.add(m.id);
      return true;
    });
  }, [query, filter, installedMap, bundled, settings.uiLang]);

  const totalInstalledBytes = installed.reduce((n, m) => n + m.rawBytes, 0);
  const langCount = ALL_LANGUAGES.length;

  const startInstall = async (model: CatalogModel) => {
    if (installing[model.id]?.progress) return;
    const ac = new AbortController();
    aborters.current[model.id] = ac;
    setInstalling((prev) => ({ ...prev, [model.id]: { progress: { modelId: model.id, phase: 'download', loaded: 0, total: model.gzBytes, sourceLabel: '', attempt: 0 }, error: null } }));
    try {
      const res = await installModel(model, settings, (p) => {
        setInstalling((prev) => ({ ...prev, [model.id]: { progress: p, error: null } }));
      }, ac.signal);
      addLog('models', 'info', `installed ${model.id} from ${res.sourceLabel}`);
      toast(t('“{name}” is installed and ready offline.', { name: model.nameEn }), 'success');
      await refreshInstalledModels();
      refreshStorage();
      setInstalling((prev) => {
        const next = { ...prev };
        delete next[model.id];
        return next;
      });
    } catch (err) {
      const aborted = err instanceof DOMException && err.name === 'AbortError';
      setInstalling((prev) => {
        const next = { ...prev };
        if (aborted) delete next[model.id];
        else next[model.id] = { progress: null, error: errMsg(err) };
        return next;
      });
      if (aborted) toast(t('Download cancelled.'), 'info');
      else {
        addLog('models', 'error', `install ${model.id} failed: ${errMsg(err)}`);
        toast(t('Installation failed') + ': ' + errMsg(err), 'error');
      }
    } finally {
      delete aborters.current[model.id];
    }
  };

  const cancelInstall = (id: string) => {
    aborters.current[id]?.abort();
  };

  const doUninstall = async () => {
    const model = uninstallTarget;
    setUninstallTarget(null);
    if (!model) return;
    try {
      await deleteModel(model.id);
      addLog('models', 'info', `removed ${model.id}`);
      await refreshInstalledModels();
      refreshStorage();
      toast(t('Model removed.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    }
  };

  const doVerify = async (model: CatalogModel) => {
    setVerifying(model.id);
    try {
      const state = await verifyInstalledModelState(model);
      if (state === 'ok') toast(t('Checksum verified.'), 'success');
      else if (state === 'restored') {
        await refreshInstalledModels();
        refreshStorage();
        toast(t('The installed pack failed verification. The previous version was restored.'), 'warn');
      } else if (state === 'removed') {
        await refreshInstalledModels();
        refreshStorage();
        toast(t('Checksum mismatch: the stored model was damaged or incomplete and has been removed.'), 'error');
      }
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    } finally {
      setVerifying(null);
    }
  };

  const doImport = async (file: File) => {
    const target = importTarget;
    setImportTarget(null);
    if (!target) return;
    try {
      await installModelFromFile(target, file);
      addLog('models', 'info', `imported ${target.id} from local file`);
      await refreshInstalledModels();
      refreshStorage();
      setInstalling((prev) => {
        const next = { ...prev };
        delete next[target.id];
        return next;
      });
      toast(t('Model verified and installed from the local file.'), 'success');
    } catch (err) {
      setInstalling((prev) => ({ ...prev, [target.id]: { progress: null, error: errMsg(err) } }));
      toast(t('Import failed') + ': ' + errMsg(err), 'error');
    }
  };

  const requestPersist = async () => {
    const ok = await requestPersistentStorage();
    refreshStorage();
    toast(ok ? t('Persistent storage granted.') : t('The browser did not grant persistent storage.'), ok ? 'success' : 'warn');
  };

  const doCheck = async () => {
    if (checking) return;
    setChecking(true);
    setCheckError(null);
    try {
      const cache = await checkForModelUpdates();
      setUpdateCache(cache);
      addLog('models', 'info', `checked for updates: upstream revision ${cache.release.revision.slice(0, 12)}`);
    } catch (err) {
      const msg = errMsg(err);
      setCheckError(msg);
      addLog('models', 'warn', `update check failed: ${msg}`);
    } finally {
      setChecking(false);
    }
  };

  const startUpdate = async (model: CatalogModel): Promise<'ok' | 'failed' | 'aborted'> => {
    if (!updateCache) return 'failed';
    if (transcriptionActive) {
      toast(t('An active transcription is using the models. Stop it before updating.'), 'warn');
      return 'failed';
    }
    if (aborters.current[model.id]) return 'failed';
    const ac = new AbortController();
    aborters.current[model.id] = ac;
    const total = updateCache.packs[model.id]?.gzBytes ?? 0;
    const label = `Hugging Face (${UPSTREAM.hfRepo})`;
    setInstalling((prev) => ({
      ...prev,
      [model.id]: { progress: { modelId: model.id, phase: 'download', loaded: 0, total, sourceLabel: label, attempt: 1 }, error: null },
    }));
    try {
      const res = await installModelUpdate(model, updateCache, {
        signal: ac.signal,
        onProgress: (p) => setInstalling((prev) => ({ ...prev, [model.id]: { progress: p, error: null } })),
      });
      if (res.outcome === 'updated') {
        addLog('models', 'info', `updated ${model.id} to revision ${updateCache.release.revision.slice(0, 12)}`);
        toast(t('“{name}” was updated to the latest revision.', { name: model.nameEn }), 'success');
      } else if (res.outcome === 'requires-app-update') {
        addLog('models', 'warn', `update ${model.id} needs a newer app (TZF${res.tzfVersion})`);
        toast(t('The latest “{name}” pack needs a newer app version. It was not installed.', { name: model.nameEn }), 'warn');
      } else {
        addLog('models', 'info', `update ${model.id}: content already matches upstream revision ${updateCache.release.revision.slice(0, 12)}`);
        toast(t('“{name}” already matches the latest upstream content.', { name: model.nameEn }), 'info');
      }
      await refreshInstalledModels();
      refreshStorage();
      setInstalling((prev) => {
        const next = { ...prev };
        delete next[model.id];
        return next;
      });
      return 'ok';
    } catch (err) {
      const aborted = err instanceof DOMException && err.name === 'AbortError';
      setInstalling((prev) => {
        const next = { ...prev };
        if (aborted) delete next[model.id];
        else next[model.id] = { progress: null, error: errMsg(err) };
        return next;
      });
      if (aborted) {
        toast(t('Download cancelled.'), 'info');
        return 'aborted';
      }
      addLog('models', 'error', `update ${model.id} failed: ${errMsg(err)}`);
      toast(t('Update failed') + ': ' + errMsg(err), 'error');
      return 'failed';
    } finally {
      delete aborters.current[model.id];
    }
  };

  const startUpdateAll = async () => {
    if (updatingAll || transcriptionActive || !updateCache) return;
    setUpdatingAll(true);
    try {
      for (const m of ASR_MODELS) {
        const st = updateStatuses.get(m.id);
        if (st?.state !== 'update-available') continue;
        const res = await startUpdate(m);
        if (res === 'aborted') break;
      }
    } finally {
      setUpdatingAll(false);
    }
  };

  const doRestore = async (model: CatalogModel) => {
    if (transcriptionActive) {
      toast(t('An active transcription is using the models. Stop it before updating.'), 'warn');
      return;
    }
    try {
      await restorePreviousModel(model.id);
      addLog('models', 'info', `restored previous version of ${model.id}`);
      await refreshInstalledModels();
      refreshStorage();
      toast(t('Previous version restored.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    }
  };

  const pendingRemote = modelSources(ASR_MODELS[0], settings);
  const locale = settings.uiLang === 'fa' ? 'fa-IR' : 'en-US';
  const checkedLabel = updateCache
    ? new Date(updateCache.checkedAt).toLocaleString(locale, { dateStyle: 'medium', timeStyle: 'short' })
    : null;
  const upstreamModifiedLabel = updateCache?.release.lastModified
    ? new Date(updateCache.release.lastModified).toLocaleDateString(locale, { dateStyle: 'medium' })
    : null;
  const commitDateLabel = updateCache?.release.commitDate
    ? new Date(updateCache.release.commitDate).toLocaleDateString(locale, { dateStyle: 'medium' })
    : null;

  return (
    <div className="page models-page" style={{ maxWidth: 1080 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Models')}</div>
          <h1 className="page-title">{t('Language packs')}</h1>
          <p className="page-sub">
            {t('TinyASR models are small, fast WebAssembly language packs. Install the ones you need; they are verified against SHA-256 checksums and then work offline.')}
          </p>
        </div>
      </div>

      <section className="card card-pad model-updates mb-4" aria-labelledby="model-updates-title">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div style={{ minWidth: 0 }}>
            <h2 id="model-updates-title" className="card-title" style={{ padding: 0 }}>
              <IconRefresh size={15} />
              {t('Model updates')}
            </h2>
            <p className="text-sm mt-1.5" style={{ color: 'var(--muted)', maxWidth: '72ch' }}>
              {t('Checks Hugging Face for newer language pack revisions. The check runs only when you ask.')}
            </p>
            <div className="model-update-meta text-xs mt-2">
              {updateCache ? (
                <>
                  <span>{t('Last checked: {time}', { time: checkedLabel ?? '' })}</span>
                  <span className="mono" title={`${UPSTREAM.hfRepo} @ ${updateCache.release.revision}`}>
                    {t('Upstream revision {sha}', { sha: updateCache.release.revision.slice(0, 10) })}
                  </span>
                  {upstreamModifiedLabel && <span>{t('Updated {date}', { date: upstreamModifiedLabel })}</span>}
                  {updateCache.release.commitTitle && (
                    <span title={commitDateLabel ?? undefined}>
                      {t('Latest commit: {title}', { title: updateCache.release.commitTitle })}
                      {commitDateLabel ? ` · ${commitDateLabel}` : ''}
                    </span>
                  )}
                </>
              ) : (
                <span>{t('Never checked')}</span>
              )}
            </div>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            {availableUpdates.length > 0 && (
              <Button
                variant="primary"
                size="sm"
                onClick={() => void startUpdateAll()}
                loading={updatingAll}
                disabled={!online || transcriptionActive || settings.modelSourceMode === 'local'}
              >
                {!updatingAll && <IconDownload size={13} />}
                {updatingAll ? t('Updating…') : `${t('Update all')} (${availableUpdates.length})`}
              </Button>
            )}
            <Button
              variant="secondary"
              size="sm"
              onClick={() => void doCheck()}
              loading={checking}
              disabled={!online || settings.modelSourceMode === 'local' || updatingAll}
            >
              {!checking && <IconRefresh size={13} />}
              {checking ? t('Checking for updates…') : t('Check for updates')}
            </Button>
          </div>
        </div>

        <div className="mt-3 grid gap-2">
          {settings.modelSourceMode === 'local' ? (
            <div className="callout text-[12.5px]">
              <IconAlert size={15} />
              <span>{t('Updates are disabled in Offline / local mode.')}</span>
            </div>
          ) : !online ? (
            <div className="callout callout-warn text-[12.5px]" role="status">
              <IconAlert size={15} />
              <span>{t('Offline. Updates can be checked when a connection is available.')}</span>
            </div>
          ) : null}

          {checkError && (
            <div className="callout callout-bad text-[12.5px]" role="alert">
              <IconAlert size={15} />
              <span style={{ overflowWrap: 'anywhere' }}>
                {t('Update check failed')}: {checkError}
              </span>
            </div>
          )}

          {transcriptionActive && (availableUpdates.length > 0 || updatingAll) && (
            <div className="callout callout-warn text-[12.5px]" role="status">
              <IconAlert size={15} />
              <span>{t('An active transcription is using the models. Stop it before updating.')}</span>
            </div>
          )}

          {updateCache && installed.length > 0 && availableUpdates.length === 0 && needsNewerApp.length === 0 && (
            <div className="model-update-summary" role="status">
              <span className="inline-flex items-center gap-1.5">
                <IconCheck size={14} /> {t('All installed models match the latest upstream revision.')}
              </span>
            </div>
          )}
          {updateCache && availableUpdates.length > 0 && (
            <div className="model-update-summary">
              <span>{t('{n} compatible update(s) available.', { n: availableUpdates.length })}</span>
            </div>
          )}
          {updateCache && needsNewerApp.length > 0 && (
            <div className="callout callout-warn text-[12.5px]" role="status">
              <IconAlert size={15} />
              <span>
                {t('{n} update(s) need a newer TinyASR runtime than this app includes and were not installed.', { n: needsNewerApp.length })}
              </span>
            </div>
          )}
        </div>
      </section>

      <div className="mb-4 grid gap-4 lg:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
        <section className="card card-pad">
          <div className="flex items-start justify-between gap-3">
            <div>
              <div className="eyebrow">{t('Browser storage')}</div>
              <div style={{ fontWeight: 650, fontSize: 15, marginTop: 3 }}>
                {storage?.supported ? `${formatBytes(storage.usage)} / ${formatBytes(storage.quota)}` : t('Unknown')}
              </div>
              <div className="text-sm mt-1" style={{ color: 'var(--muted)' }}>
                {installed.length} {t('installed packs')} · {formatBytes(totalInstalledBytes)} · {langCount} {t('languages in the catalog')}
              </div>
            </div>
            {storage?.persisted === true ? (
              <span className="badge badge-good">
                <span className="dot" /> {t('Granted')}
              </span>
            ) : (
              <Button size="sm" variant="secondary" onClick={() => void requestPersist()}>
                <IconShield size={14} />
                {t('Request persistent storage')}
              </Button>
            )}
          </div>
          {storage?.supported && storage.quota > 0 && (
            <div className="mt-3">
              <ProgressBar value={Math.min(1, storage.usage / storage.quota)} />
            </div>
          )}
          {storage?.persisted !== true && (
            <div className="callout callout-warn mt-3 text-[12.5px]">
              <IconAlert size={15} />
              <span>
                {t('Best-effort storage: the browser may evict stored models and projects when disk space runs low. Keep exports or install the app for better retention.')}
              </span>
            </div>
          )}
        </section>

        <section className="card card-pad grid gap-3.5">
          <div>
            <div className="eyebrow">{t('Model source')}</div>
            <div className="mt-2">
              <Segmented
                ariaLabel={t('Model source')}
                value={settings.modelSourceMode}
                onChange={(v) => setSettings({ modelSourceMode: v })}
                options={[
                  { value: 'auto', label: t('Auto') },
                  { value: 'remote', label: t('Remote only') },
                  { value: 'local', label: t('Offline / local') },
                ]}
                small
              />
            </div>
            <div className="field-hint">
              {settings.modelSourceMode === 'auto' &&
                t('Tries the bundled copy in this app first, then your mirror, then Hugging Face and GitHub.')}
              {settings.modelSourceMode === 'remote' &&
                t('Skips the bundled preview copies and downloads from the mirrors below.')}
              {settings.modelSourceMode === 'local' &&
                t('Never downloads: only bundled preview packs and models imported from local files can be installed.')}
            </div>
          </div>
          {settings.modelSourceMode !== 'local' && (
            <>
              <div>
                <label className="field-label" htmlFor="custom-mirror">
                  {t('Custom model mirror (optional)')}
                </label>
                <input
                  id="custom-mirror"
                  className="input mono"
                  style={{ fontSize: 12.5 }}
                  value={settings.customMirror}
                  placeholder="https://mirror.example.com/tinyasr"
                  spellCheck={false}
                  onChange={(e) => setSettings({ customMirror: e.target.value })}
                />
                <div className="field-hint">
                  {t('A base URL that serves the same .tzf.gz files by file name. Files are still verified against the pinned checksum, so a mirror can never alter a model.')}
                </div>
              </div>
              <div className="switch-row" style={{ padding: 0, borderTop: 'none', alignItems: 'center' }}>
                <div>
                  <div className="sw-title" style={{ fontSize: 13.5 }}>
                    {t('Use GitHub raw as an extra mirror')}
                  </div>
                  <div className="sw-desc">{t('Falls back to the upstream repository at the pinned commit.')}</div>
                </div>
                <Switch label={t('Use GitHub raw as an extra mirror')} checked={settings.useGithubMirror} onChange={(v) => setSettings({ useGithubMirror: v })} />
              </div>
            </>
          )}
          <div className="text-xs" style={{ color: 'var(--muted)' }}>
            {t('Pinned upstream')}: <span className="mono">{UPSTREAM.commit.slice(0, 12)}</span> · {pendingRemote.length} {t('sources')}
          </div>
        </section>
      </div>

      <div className="mb-3 flex flex-wrap items-center gap-2.5">
        <div className="search-field" style={{ flex: '1 1 240px', maxWidth: 360 }}>
          <IconSearch size={15} />
          <input
            type="search"
            className="input"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder={t('Search models or languages…')}
            aria-label={t('Search models or languages…')}
          />
        </div>
        <Segmented
          ariaLabel={t('Filter')}
          value={filter}
          onChange={setFilter}
          options={[
            { value: 'all', label: `${t('All')} · ${ASR_MODELS.length}` },
            { value: 'installed', label: `${t('Installed')} · ${installed.length}` },
            { value: 'bundled', label: `${t('Bundled')} · ${BUNDLED_PREVIEW_MODELS.length}` },
          ]}
          small
        />
        <span className="text-xs ms-auto" style={{ color: 'var(--muted)' }}>
          {list.length} {t('models')}
        </span>
      </div>

      {list.length === 0 ? (
        <div className="card empty">
          <div className="empty-icon">
            <IconSearch size={20} />
          </div>
          <h3>{t('No results')}</h3>
          <p>{t('No models match this search or filter.')}</p>
        </div>
      ) : (
        <div className="card" style={{ overflow: 'hidden' }}>
          {list.map((m) => (
            <ModelRow
              key={m.id}
              model={m}
              installed={installedMap.get(m.id)}
              bundled={Boolean(bundled[m.id])}
              state={installing[m.id]}
              verifying={verifying === m.id}
              update={updateStatuses.get(m.id)}
              backup={backupIds.has(m.id)}
              updateBlocked={transcriptionActive || !online}
              onInstall={() => void startInstall(m)}
              onCancel={() => cancelInstall(m.id)}
              onRemove={() => setUninstallTarget(m)}
              onVerify={() => void doVerify(m)}
              onUpdate={() => void startUpdate(m)}
              onRestore={() => void doRestore(m)}
              onImport={() => {
                setImportTarget(m);
                importRef.current?.click();
              }}
            />
          ))}
        </div>
      )}

      <input
        ref={importRef}
        type="file"
        accept=".tzf,.gz,.tzf.gz,application/gzip"
        className="sr-only"
        tabIndex={-1}
        aria-hidden="true"
        onChange={(e) => {
          const f = e.target.files?.[0];
          e.target.value = '';
          if (f) void doImport(f);
        }}
      />

      <p className="mt-4 flex items-start gap-2 text-xs" style={{ color: 'var(--muted)', maxWidth: '82ch' }}>
        <IconAlert size={14} />
        <span>
          {t('Models come from the upstream TinyASR project by Telegram (GPL-3.0-or-later). Each file is checked against the SHA-256 of its uncompressed bytes, which is identical across the bundled copy, Hugging Face and GitHub.')}{' '}
          <a href="#/licenses" style={{ textDecoration: 'underline' }}>
            {t('Licenses')}
          </a>
        </span>
      </p>

      <ConfirmDialog
        open={Boolean(uninstallTarget)}
        title={t('Remove model?')}
        body={`${uninstallTarget?.nameEn ?? ''}: ${t('It will need to be downloaded again before it can be used offline.')}`}
        confirmLabel={t('Remove')}
        danger
        onCancel={() => setUninstallTarget(null)}
        onConfirm={() => void doUninstall()}
      />
    </div>
  );
}

function ModelRow(props: {
  model: CatalogModel;
  installed: ModelMeta | undefined;
  bundled: boolean;
  state: InstallState | undefined;
  verifying: boolean;
  update?: ModelUpdateStatus;
  backup: boolean;
  updateBlocked: boolean;
  onInstall: () => void;
  onCancel: () => void;
  onRemove: () => void;
  onVerify: () => void;
  onUpdate: () => void;
  onRestore: () => void;
  onImport: () => void;
}) {
  const { model: m, installed, bundled, state, verifying, update, backup } = props;
  const t = useT();
  const settings = useSettings();
  const progress = state?.progress ?? null;
  const busy = Boolean(progress);
  const pct = progress && progress.total > 0 ? Math.min(1, progress.loaded / progress.total) : 0;
  const phaseText = !progress
    ? ''
    : progress.phase === 'download'
      ? t('Downloading…') + (progress.sourceLabel ? ` · ${progress.sourceLabel}` : '')
      : progress.phase === 'decompress'
        ? t('Unpacking…')
        : progress.phase === 'verify'
          ? t('Verifying checksum…')
          : progress.phase === 'store'
            ? t('Saving to browser storage…')
            : t('Finishing…');
  return (
    <div
      className="model-row"
      data-model-id={m.id}
      data-installed={installed ? 'true' : 'false'}
      data-update-state={installed ? (update?.state ?? 'none') : 'none'}
      data-has-backup={backup ? 'true' : 'false'}
    >
      <div style={{ minWidth: 0 }}>
        <div className="flex flex-wrap items-center gap-1.5">
          <span className="model-name">{m.nameEn}</span>
          {m.nameNative && m.nameNative !== m.nameEn && <span className="text-xs" style={{ color: 'var(--muted)' }} lang="fa" dir="auto">{m.nameNative}</span>}
          {installed && (
            <span className="badge badge-good">
              <IconCheck size={11} /> {t('Installed')}
            </span>
          )}
          {installed && update?.state === 'update-available' && <span className="badge badge-accent">{t('Update available')}</span>}
          {installed && update?.state === 'requires-app-update' && <span className="badge badge-warn">{t('Requires app update')}</span>}
          {installed && update?.state === 'up-to-date' && <span className="badge badge-good">{t('Up to date')}</span>}
          {!installed && bundled && <span className="badge badge-accent">{t('Bundled preview')}</span>}
          {!installed && !bundled && m.featured > 0 && <span className="badge">{t('Featured')}</span>}
        </div>
        <div className="model-langs">{languagesLabel(m, settings.uiLang)}</div>
        <div className="model-meta">
          <span>{formatBytes(m.gzBytes)} {t('download')}</span>
          <span>{formatBytes(m.rawBytes)} {t('on disk')}</span>
          <span className="mono" title={`SHA-256 ${installed?.sha256 ?? m.sha256}`}>
            sha256:{(installed?.sha256 ?? m.sha256).slice(0, 10)}…
          </span>
          {installed && installed.sourceLabel && <span>{t('from')} {installed.sourceLabel}</span>}
          {installed && update?.installedRevision && (
            <span className="mono" title={update.installedRevision}>
              {t('Installed revision {sha}', { sha: update.installedRevision.slice(0, 8) })}
            </span>
          )}
          {installed && update && (update.state === 'update-available' || update.state === 'requires-app-update') && update.latestRevision && (
            <span className="mono" title={update.latestGzSha256 ?? undefined}>
              {t('Latest revision {sha}', { sha: update.latestRevision.slice(0, 8) })}
              {update.latestGzBytes ? ` · ${formatBytes(update.latestGzBytes)}` : ''}
            </span>
          )}
          {m.note && <span>{m.note}</span>}
        </div>

        {installed && update?.state === 'requires-app-update' && (
          <div className="model-update-hint">
            {t('This revision requires a newer TinyASR runtime than this app includes.')}
            {update.requiredTzfVersion ? ` (TZF${update.requiredTzfVersion})` : ''}
          </div>
        )}

        {state?.error && (
          <div className="callout callout-bad mt-2 text-[12.5px]" role="alert">
            <IconAlert size={15} />
            <span style={{ overflowWrap: 'anywhere' }}>{state.error}</span>
          </div>
        )}

        {progress && (
          <div className="mt-2 grid gap-1.5">
            <div className="flex items-center justify-between text-xs" style={{ color: 'var(--muted)' }}>
              <span className="inline-flex items-center gap-1.5">
                <span className="dot" style={{ color: 'var(--accent)' }} />
                {phaseText}
              </span>
              <span className="tabular-nums">
                {progress.phase === 'download'
                  ? `${formatBytes(progress.loaded)} / ${formatBytes(progress.total)} · ${Math.round(pct * 100)}%`
                  : ''}
              </span>
            </div>
            <ProgressBar value={pct} indeterminate={progress.phase !== 'download'} />
          </div>
        )}
      </div>

      <div className="model-actions">
        {busy ? (
          <Button size="sm" variant="secondary" onClick={props.onCancel}>
            <IconX size={13} />
            {t('Cancel')}
          </Button>
        ) : installed ? (
          <>
            {update?.state === 'update-available' && (
              <Button size="sm" variant="primary" onClick={props.onUpdate} disabled={props.updateBlocked}>
                <IconDownload size={13} />
                {t('Update')}
              </Button>
            )}
            <Button size="sm" variant="secondary" onClick={props.onVerify} loading={verifying}>
              <IconShield size={13} />
              {t('Verify')}
            </Button>
            {backup && (
              <Button size="sm" variant="ghost" onClick={props.onRestore} disabled={props.updateBlocked} title={t('Restore the previous version of this model')}>
                <IconRefresh size={13} />
                {t('Restore previous')}
              </Button>
            )}
            <Button size="sm" variant="ghost" onClick={props.onRemove}>
              <IconTrash size={13} />
              {t('Remove')}
            </Button>
          </>
        ) : (
          <>
            <Button size="sm" variant="primary" onClick={props.onInstall}>
              <IconDownload size={13} />
              {t('Download')}
            </Button>
            <Button size="sm" variant="ghost" onClick={props.onImport} title={t('Import a .tzf or .tzf.gz file from this computer and verify it')}>
              <IconUpload size={13} />
              {t('Import file')}
            </Button>
          </>
        )}
      </div>
    </div>
  );
}
