// Project card used on the Home (recent) and Projects pages.

import type { ProjectSummary } from '../lib/types';
import { useT } from '../lib/i18n';
import { useSettings } from '../lib/settings';
import { projectPath } from '../lib/router';
import { languageName } from '../lib/models/catalog';
import { applyTextStyle } from '../lib/text/persian';
import { formatClock, formatRelativeTime } from '../lib/util';
import { Dropdown } from './ui';
import { IconAudio, IconCopy, IconDownload, IconFilm, IconHeadphones, IconMore, IconPencil, IconTrash } from './Icons';

export interface ProjectCardActions {
  onRename: (p: ProjectSummary) => void;
  onDuplicate: (p: ProjectSummary) => void;
  onExport: (p: ProjectSummary) => void;
  onDelete: (p: ProjectSummary) => void;
}

export function statusBadgeClass(status: ProjectSummary['status']): string {
  switch (status) {
    case 'ready':
      return 'badge badge-good';
    case 'transcribing':
      return 'badge badge-warn';
    case 'error':
      return 'badge badge-bad';
    default:
      return 'badge';
  }
}

export function statusLabel(status: ProjectSummary['status'], t: (k: string) => string): string {
  switch (status) {
    case 'ready':
      return t('Ready');
    case 'transcribing':
      return t('Interrupted');
    case 'error':
      return t('Error');
    default:
      return t('Draft');
  }
}

export function ProjectCard({ p, actions, menu }: { p: ProjectSummary; actions?: ProjectCardActions; menu?: boolean }) {
  const t = useT();
  const settings = useSettings();
  const snippet = applyTextStyle(p.snippet, { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits });
  const kindLabel = p.kind === 'recording' ? 'Live recording' : p.kind === 'video' ? 'Video' : 'Audio';
  const lang = p.language ? languageName(p.language, settings.uiLang) : '';
  const KindIcon = p.kind === 'recording' ? IconHeadphones : p.kind === 'video' ? IconFilm : IconAudio;
  return (
    <article className="project-card" data-project-id={p.id}>
      <div className="flex items-start gap-2" style={{ paddingInlineEnd: menu ? 30 : 0 }}>
        <div style={{ minWidth: 0, flex: 1 }}>
          <a href={projectPath(p.id)} className="project-name block hover:underline" style={{ textDecorationThickness: 1.5, textUnderlineOffset: 3 }} title={p.name}>
            {p.name}
          </a>
        </div>
      </div>
      <p className="project-snippet" dir="auto">
        {snippet || t('No transcript text yet.')}
      </p>
      <div className="project-meta">
        <span className="inline-flex items-center gap-1">
          <KindIcon size={13} />
          {t(kindLabel)}
        </span>
        {p.duration > 0 && <span>{formatClock(p.duration)}</span>}
        {lang && <span>{lang}</span>}
        <span>
          {p.words} {t('words')}
        </span>
      </div>
      <div className="project-foot">
        <span className={statusBadgeClass(p.status)}>
          {p.status === 'transcribing' && <span className="dot" aria-hidden="true" />}
          {statusLabel(p.status, t)}
        </span>
        <span className="flex items-center gap-2">
          <span className="text-xs" style={{ color: 'var(--muted)' }} title={new Date(p.updatedAt).toLocaleString()}>
            {formatRelativeTime(p.updatedAt)}
          </span>
          <a href={projectPath(p.id)} className="btn btn-secondary btn-sm">
            {t('Open')}
          </a>
        </span>
      </div>
      {menu && actions && (
        <div className="icon-menu">
          <Dropdown
            trigger={(props) => (
              <button type="button" className="btn btn-ghost btn-icon btn-sm" aria-label={`${t('Project options')}: ${p.name}`} {...props}>
                <IconMore size={16} />
              </button>
            )}
          >
            {() => (
              <>
                <button type="button" role="menuitem" className="menu-item" onClick={() => actions.onRename(p)}>
                  <IconPencil size={14} /> {t('Rename')}
                </button>
                <button type="button" role="menuitem" className="menu-item" onClick={() => actions.onDuplicate(p)}>
                  <IconCopy size={14} /> {t('Duplicate')}
                </button>
                <button type="button" role="menuitem" className="menu-item" onClick={() => actions.onExport(p)}>
                  <IconDownload size={14} /> {t('Export')}
                </button>
                <button type="button" role="menuitem" className="menu-item menu-item-danger" onClick={() => actions.onDelete(p)}>
                  <IconTrash size={14} /> {t('Delete')}
                </button>
              </>
            )}
          </Dropdown>
        </div>
      )}
    </article>
  );
}
