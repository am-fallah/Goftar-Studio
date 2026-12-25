// Projects list: search, sort, rename, duplicate, delete, import/export JSON bundles and open transcripts.

import { useMemo, useRef, useState } from 'react';
import { useT } from '../lib/i18n';
import { useProjects, refreshProjects } from '../lib/hooks';
import { useSettings } from '../lib/settings';
import {
  deleteProject,
  duplicateProject,
  getProject,
  importProjectJson,
  serializeProject,
  putProject,
  deleteAllProjects,
} from '../lib/projects/store';
import { estimateStorage } from '../lib/models/store';
import { downloadBlob, formatBytes, sanitizeFileName } from '../lib/util';
import { navigate } from '../lib/router';
import type { ProjectSummary } from '../lib/types';
import { ProjectCard } from '../components/ProjectCard';
import { toast } from '../components/Toasts';
import { Button, ConfirmDialog, Modal } from '../components/ui';
import {
  IconAlert,
  IconAudio,
  IconFolder,
  IconLock,
  IconSearch,
  IconTrash,
  IconUpload,
} from '../components/Icons';

type SortKey = 'updated' | 'created' | 'name' | 'duration';

function errMsg(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

export function ProjectsPage() {
  const t = useT();
  const settings = useSettings();
  const { rows, loaded, refresh } = useProjects();
  const [query, setQuery] = useState('');
  const [sort, setSort] = useState<SortKey>('updated');
  const [renameTarget, setRenameTarget] = useState<ProjectSummary | null>(null);
  const [renameValue, setRenameValue] = useState('');
  const [deleteTarget, setDeleteTarget] = useState<ProjectSummary | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [clearOpen, setClearOpen] = useState(false);
  const [usage, setUsage] = useState<{ usage: number; quota: number; persisted: boolean; supported: boolean } | null>(null);
  const importRef = useRef<HTMLInputElement>(null);

  // Storage snapshot for the eviction notice.
  useMemo(() => {
    void estimateStorage().then((s) => {
      setUsage({ usage: s.usage, quota: s.quota, persisted: s.persisted === true, supported: s.supported });
    });
  }, [rows.length]);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    const list = q
      ? rows.filter((p) => p.name.toLowerCase().includes(q) || p.snippet.toLowerCase().includes(q) || p.language.toLowerCase().includes(q))
      : rows.slice();
    switch (sort) {
      case 'created':
        list.sort((a, b) => b.createdAt - a.createdAt);
        break;
      case 'name':
        list.sort((a, b) => a.name.localeCompare(b.name, settings.uiLang === 'fa' ? 'fa' : 'en'));
        break;
      case 'duration':
        list.sort((a, b) => b.duration - a.duration);
        break;
      case 'updated':
      default:
        list.sort((a, b) => b.updatedAt - a.updatedAt);
        break;
    }
    return list;
  }, [rows, query, sort, settings.uiLang]);

  const openRename = (p: ProjectSummary) => {
    setRenameTarget(p);
    setRenameValue(p.name);
  };

  const doRename = async () => {
    const p = renameTarget;
    if (!p) return;
    const clean = renameValue.trim();
    setRenameTarget(null);
    if (!clean || clean === p.name) return;
    setBusyId(p.id);
    try {
      const full = await getProject(p.id);
      if (!full) throw new Error(t('Project not found'));
      full.name = clean;
      full.updatedAt = Date.now();
      await putProject(full);
      await refresh();
      toast(t('Project renamed.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    } finally {
      setBusyId(null);
    }
  };

  const doDuplicate = async (p: ProjectSummary) => {
    setBusyId(p.id);
    try {
      const copy = await duplicateProject(p.id);
      await refresh();
      if (copy) toast(t('Project duplicated.'), 'success');
      else toast(t('Project not found'), 'error');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    } finally {
      setBusyId(null);
    }
  };

  const doExport = async (p: ProjectSummary) => {
    try {
      const full = await getProject(p.id);
      if (!full) throw new Error(t('Project not found'));
      const blob = new Blob([serializeProject(full)], { type: 'application/json' });
      downloadBlob(blob, `${sanitizeFileName(p.name) || 'project'}.goftar.json`);
      toast(t('Project exported as JSON.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    }
  };

  const doDelete = async () => {
    const p = deleteTarget;
    setDeleteTarget(null);
    if (!p) return;
    setBusyId(p.id);
    try {
      await deleteProject(p.id);
      await refresh();
      toast(t('Project deleted.'), 'success');
    } catch (err) {
      toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
    } finally {
      setBusyId(null);
    }
  };

  const doImport = async (file: File) => {
    try {
      const text = await file.text();
      const project = await importProjectJson(text);
      await refresh();
      toast(t('Project imported.'), 'success');
      navigate(`/project/${encodeURIComponent(project.id)}`);
    } catch (err) {
      toast(t('Import failed') + ': ' + errMsg(err), 'error');
    }
  };

  const totalWords = rows.reduce((n, r) => n + r.words, 0);

  return (
    <div className="page" style={{ maxWidth: 1120 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Projects')}</div>
          <h1 className="page-title">{t('Your transcripts')}</h1>
          <p className="page-sub">
            {rows.length} {t('projects')} · {totalWords} {t('words')} · {t('stored only in this browser')}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <Button variant="secondary" onClick={() => importRef.current?.click()}>
            <IconUpload size={15} />
            {t('Import project')}
          </Button>
          <input
            ref={importRef}
            type="file"
            accept="application/json,.json,.goftar"
            className="sr-only"
            tabIndex={-1}
            aria-hidden="true"
            onChange={(e) => {
              const f = e.target.files?.[0];
              e.target.value = '';
              if (f) void doImport(f);
            }}
          />
          <Button variant="primary" onClick={() => navigate('/audio')}>
            <IconAudio size={15} />
            {t('Transcribe files')}
          </Button>
        </div>
      </div>

      {usage && !usage.persisted && rows.length > 0 && (
        <div className="callout callout-warn mb-4 text-[12.5px]" role="note">
          <IconAlert size={15} />
          <span>
            {t(
              'Best-effort — the browser may evict stored models and projects when disk space runs low. Keep exports or install the app for better retention.',
            )}{' '}
            {usage.supported ? `${formatBytes(usage.usage)} / ${formatBytes(usage.quota)}` : ''}
          </span>
        </div>
      )}

      {rows.length > 0 && (
        <div className="mb-4 flex flex-wrap items-center gap-2.5">
          <div className="search-field" style={{ flex: '1 1 240px', maxWidth: 380 }}>
            <IconSearch size={15} />
            <input
              className="input"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder={t('Search projects…')}
              aria-label={t('Search projects…')}
              type="search"
            />
          </div>
          <div className="flex items-center gap-2" style={{ marginInlineStart: 'auto' }}>
            <span className="text-xs" style={{ color: 'var(--muted)' }}>
              {t('Sort by')}
            </span>
            <select
              className="select select-sm"
              style={{ width: 'auto' }}
              value={sort}
              onChange={(e) => setSort(e.target.value as SortKey)}
              aria-label={t('Sort by')}
            >
              <option value="updated">{t('Last updated')}</option>
              <option value="created">{t('Newest first')}</option>
              <option value="name">{t('Name')}</option>
              <option value="duration">{t('Duration')}</option>
            </select>
          </div>
        </div>
      )}

      {!loaded ? (
        <div className="project-grid">
          <div className="skeleton h-40" />
          <div className="skeleton h-40" />
          <div className="skeleton h-40" />
        </div>
      ) : rows.length === 0 ? (
        <div className="card empty">
          <div className="empty-icon">
            <IconFolder size={22} />
          </div>
          <h2 style={{ fontSize: 18 }}>{t('No projects yet')}</h2>
          <p style={{ maxWidth: '50ch' }}>
            {t('Your transcripts will appear here. Start with a live recording or drop a file.')}
          </p>
          <div className="mt-2 flex flex-wrap justify-center gap-2">
            <Button variant="primary" size="sm" onClick={() => navigate('/live')}>
              {t('Record live')}
            </Button>
            <Button size="sm" onClick={() => navigate('/audio')}>
              {t('Transcribe files')}
            </Button>
          </div>
        </div>
      ) : filtered.length === 0 ? (
        <div className="card empty">
          <div className="empty-icon">
            <IconSearch size={20} />
          </div>
          <h3>{t('No results')}</h3>
          <p>{t('No projects match your search.')}</p>
          <Button size="sm" variant="ghost" onClick={() => setQuery('')}>
            {t('Clear search')}
          </Button>
        </div>
      ) : (
        <div className="project-grid">
          {filtered.map((p) => (
            <div key={p.id} style={{ opacity: busyId === p.id ? 0.55 : 1, transition: 'opacity 120ms' }}>
              <ProjectCard
                p={p}
                menu
                actions={{
                  onRename: openRename,
                  onDuplicate: (x) => void doDuplicate(x),
                  onExport: (x) => void doExport(x),
                  onDelete: (x) => setDeleteTarget(x),
                }}
              />
            </div>
          ))}
        </div>
      )}

      <div className="mt-8 flex flex-wrap items-center justify-between gap-3 rounded-2xl border px-4 py-3 text-xs" style={{ borderColor: 'var(--line)', color: 'var(--muted)' }}>
        <span className="inline-flex items-center gap-2">
          <IconLock size={14} />
          {t('Projects and models are stored only in this browser profile. Nothing is uploaded.')}
        </span>
        {rows.length > 0 && (
          <Button size="sm" variant="ghost" onClick={() => setClearOpen(true)}>
            <IconTrash size={13} />
            {t('Delete all projects')}
          </Button>
        )}
      </div>

      {/* Rename dialog */}
      <Modal
        open={Boolean(renameTarget)}
        onClose={() => setRenameTarget(null)}
        title={t('Rename project')}
        footer={
          <>
            <Button variant="ghost" onClick={() => setRenameTarget(null)}>
              {t('Cancel')}
            </Button>
            <Button variant="primary" onClick={() => void doRename()} data-autofocus>
              {t('Save')}
            </Button>
          </>
        }
      >
        <label className="field-label" htmlFor="rename-project-input">
          {t('Project name')}
        </label>
        <input
          id="rename-project-input"
          className="input"
          value={renameValue}
          maxLength={140}
          onChange={(e) => setRenameValue(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter') void doRename();
          }}
        />
      </Modal>

      <ConfirmDialog
        open={Boolean(deleteTarget)}
        title={t('Delete project?')}
        body={`${deleteTarget?.name ?? ''} — ${t('This removes the transcript, subtitles and any stored media for this project. It cannot be undone.')}`}
        confirmLabel={t('Delete')}
        danger
        onCancel={() => setDeleteTarget(null)}
        onConfirm={() => void doDelete()}
      />

      <ConfirmDialog
        open={clearOpen}
        title={t('Delete all projects?')}
        body={t('All projects, transcripts and stored media in this browser will be removed. Installed models are kept. This cannot be undone.')}
        confirmLabel={t('Delete all projects')}
        danger
        onCancel={() => setClearOpen(false)}
        onConfirm={async () => {
          setClearOpen(false);
          try {
            await deleteAllProjects();
            await refreshProjects();
            toast(t('All projects deleted.'), 'success');
          } catch (err) {
            toast(t('Something went wrong') + ': ' + errMsg(err), 'error');
          }
        }}
      />
    </div>
  );
}
