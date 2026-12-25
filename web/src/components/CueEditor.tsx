// Subtitle cue editor: auto-generated cues from the transcript, with non-destructive customization.
// Once a cue is edited the list becomes "custom" (project.cues); "Regenerate from transcript" returns to automatic.

import { useMemo, useState } from 'react';
import type { Cue, CueSettings, Project } from '../lib/types';
import { useT } from '../lib/i18n';
import { useSettings } from '../lib/settings';
import {
  buildCues,
  customizeCues,
  deleteCueAt,
  editCue,
  insertCueAfter,
} from '../lib/text/subtitles';
import { applyTextStyle, detectTextDirection } from '../lib/text/persian';
import { formatTimestamp, parseTimestamp } from '../lib/util';
import { toast } from '../components/Toasts';
import { AutoTextarea } from './AutoTextarea';
import { Button, ConfirmDialog } from './ui';
import { IconAlert, IconPlus, IconRefresh, IconSubtitles, IconTrash, IconWave } from './Icons';

export interface CueEditorProps {
  project: Project;
  onChange: (next: Project) => void;
  activeTime: number;
  onSeek: (t: number, play?: boolean) => void;
  playing: boolean;
}

const NUM_FIELDS: Array<{ key: keyof CueSettings; label: string; min: number; max: number; step: number }> = [
  { key: 'maxChars', label: 'Max characters per line', min: 12, max: 90, step: 1 },
  { key: 'maxDuration', label: 'Max duration (s)', min: 1, max: 20, step: 0.5 },
  { key: 'minDuration', label: 'Min duration (s)', min: 0.2, max: 5, step: 0.1 },
  { key: 'hold', label: 'Reading hold (s)', min: 0, max: 3, step: 0.05 },
];

export function CueEditor({ project, onChange, activeTime, onSeek }: CueEditorProps) {
  const t = useT();
  const settings = useSettings();
  const [confirmRegen, setConfirmRegen] = useState(false);
  const custom = project.cues !== null;
  const cues: Cue[] = useMemo(
    () => project.cues ?? buildCues(project.segments, project.cueSettings),
    [project.cues, project.segments, project.cueSettings],
  );
  const styleOpts = { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits };
  const fontSize = settings.editorFontSize || 16;

  const activeIdx = useMemo(() => {
    for (let i = cues.length - 1; i >= 0; i--) {
      if (activeTime >= cues[i].start && activeTime < cues[i].end) return i;
    }
    return -1;
  }, [cues, activeTime]);

  const commitCues = (next: Cue[]) => {
    onChange({ ...project, cues: customizeCues(next), updatedAt: Date.now() });
  };

  const patchSettings = (patch: Partial<CueSettings>) => {
    onChange({ ...project, cueSettings: { ...project.cueSettings, ...patch }, updatedAt: Date.now() });
  };

  const edit = (id: string, patch: Partial<Pick<Cue, 'text' | 'start' | 'end'>>) => {
    const base = project.cues ?? cues;
    commitCues(editCue(base, id, patch));
  };

  const insertAfter = (index: number) => {
    const base = project.cues ?? cues;
    const next = insertCueAfter(base, index);
    commitCues(next);
    const created = next[index + 1];
    if (created) {
      requestAnimationFrame(() => {
        document.getElementById(`cue-text-${created.id}`)?.focus();
      });
    }
  };

  const remove = (index: number) => {
    const base = project.cues ?? cues;
    commitCues(deleteCueAt(base, index));
  };

  const regenerate = () => {
    setConfirmRegen(false);
    onChange({ ...project, cues: null, updatedAt: Date.now() });
    toast(t('Subtitles regenerated from the transcript.'), 'info');
  };

  const offset = project.offset;
  const fmtNum = (n: number) => (settings.uiLang === 'fa' && settings.persianDigits ? String(n).replace(/[0-9]/g, (d) => '۰۱۲۳۴۵۶۷۸۹'[Number(d)]) : String(n));

  return (
    <div className="card" style={{ overflow: 'visible' }}>
      <div className="cue-toolbar" style={{ borderRadius: '16px 16px 0 0' }}>
        <div className="flex flex-wrap items-center gap-2" style={{ marginInlineEnd: 'auto' }}>
          <span className={`badge ${custom ? 'badge-warn' : 'badge-accent'}`}>
            <IconSubtitles size={12} />
            {custom ? t('Customized') : t('Auto-generated from the transcript')}
          </span>
          <span className="badge">
            {cues.length} {t('Cues')}
          </span>
          {custom ? (
            <Button size="sm" variant="secondary" onClick={() => setConfirmRegen(true)}>
              <IconRefresh size={13} />
              {t('Regenerate from transcript')}
            </Button>
          ) : null}
          {custom ? (
            <Button size="sm" variant="ghost" onClick={() => setConfirmRegen(true)}>
              {t('Reset to automatic')}
            </Button>
          ) : null}
        </div>

        {NUM_FIELDS.map((f) => (
          <label key={f.key} className="cue-field">
            {t(f.label)}
            <input
              type="number"
              min={f.min}
              max={f.max}
              step={f.step}
              value={project.cueSettings[f.key]}
              onChange={(e) => {
                const v = Number(e.target.value);
                if (Number.isFinite(v)) patchSettings({ [f.key]: Math.max(f.min, Math.min(f.max, v)) } as Partial<CueSettings>);
              }}
            />
          </label>
        ))}
        <label className="cue-field">
          {t('Max lines')}
          <select
            className="select select-sm"
            style={{ width: 58 }}
            value={project.cueSettings.maxLines}
            onChange={(e) => patchSettings({ maxLines: Number(e.target.value) === 1 ? 1 : 2 })}
            aria-label={t('Max lines')}
          >
            <option value={1}>1</option>
            <option value={2}>2</option>
          </select>
        </label>
        <label className="cue-field">
          {t('Global offset (s)')}
          <input
            type="number"
            step={0.1}
            min={-3600}
            max={3600}
            value={offset}
            onChange={(e) => {
              const v = Number(e.target.value);
              if (Number.isFinite(v)) onChange({ ...project, offset: Math.max(-3600, Math.min(3600, v)), updatedAt: Date.now() });
            }}
          />
        </label>
      </div>

      {offset !== 0 && (
        <div className="flex items-center gap-2 px-4 py-2 text-xs" style={{ color: 'var(--muted)', borderBottom: '1px solid var(--line)' }}>
          <IconAlert size={13} />
          {t('Positive values move subtitles later. Applied on export when enabled.')}
        </div>
      )}

      <div className="flex items-start gap-2 px-4 py-2.5 text-xs" style={{ color: 'var(--muted)', borderBottom: '1px solid var(--line)' }}>
        <span>
          {custom
            ? t('Editing a cue switches to custom cues so your subtitle work is never lost. Settings changes do not overwrite custom cues.')
            : t('Cues are generated automatically from the transcript. Editing any cue switches to custom cues so your subtitle work is never lost.')}
        </span>
      </div>

      {cues.length === 0 ? (
        <div className="empty">
          <div className="empty-icon">
            <IconSubtitles size={20} />
          </div>
          <h3>{project.segments.length === 0 ? t('No transcript text yet.') : t('Generate subtitles from the transcript. Edit any cue, then export SRT, WebVTT or SBV.')}</h3>
          <div className="mt-2 flex flex-wrap justify-center gap-2">
            <Button size="sm" variant="secondary" onClick={() => insertAfter(-1)}>
              <IconPlus size={14} />
              {t('Add a blank cue')}
            </Button>
            {custom && project.segments.length > 0 && (
              <Button size="sm" variant="ghost" onClick={() => setConfirmRegen(true)}>
                <IconRefresh size={14} />
                {t('Regenerate from transcript')}
              </Button>
            )}
          </div>
        </div>
      ) : (
        <div className="cue-list">
          {cues.map((cue, i) => {
            const isActive = i === activeIdx;
            const shown = applyTextStyle(cue.text, styleOpts);
            const dir = detectTextDirection(shown);
            return (
              <div key={cue.id} className={`cue-row${isActive ? ' active' : ''}`} data-cue-id={cue.id}>
                <div className="cue-index" aria-hidden="true">
                  {fmtNum(i + 1)}
                </div>
                <div style={{ minWidth: 0 }}>
                  <div className="cue-times">
                    <button type="button" className="mini-btn" onClick={() => onSeek(cue.start, true)} title={t('Play')} aria-label={`${t('Play')} ${t('Cue {n}: {a} to {b}', { n: fmtNum(i + 1), a: formatTimestamp(cue.start, '.'), b: formatTimestamp(cue.end, '.') })}`}>
                      <IconWave size={13} />
                    </button>
                    <input
                      className="cue-time"
                      style={{ width: 92 }}
                      defaultValue={formatTimestamp(cue.start, '.')}
                      key={`s-${cue.id}-${cue.start}`}
                      aria-label={`${t('Cue {n}: {a} to {b}', { n: i + 1, a: formatTimestamp(cue.start, '.'), b: formatTimestamp(cue.end, '.') })} — ${t('Start')}`}
                      onBlur={(e) => {
                        const v = parseTimestamp(e.target.value);
                        if (v === null) e.target.value = formatTimestamp(cue.start, '.');
                        else if (Math.abs(v - cue.start) > 0.0005) edit(cue.id, { start: v });
                      }}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') e.currentTarget.blur();
                        if (e.key === 'Escape') {
                          e.currentTarget.value = formatTimestamp(cue.start, '.');
                          e.currentTarget.blur();
                        }
                      }}
                    />
                    <span style={{ color: 'var(--faint)' }}>→</span>
                    <input
                      className="cue-time"
                      style={{ width: 92 }}
                      defaultValue={formatTimestamp(cue.end, '.')}
                      key={`e-${cue.id}-${cue.end}`}
                      aria-label={`${t('End')} — ${t('Cue {n}: {a} to {b}', { n: i + 1, a: formatTimestamp(cue.start, '.'), b: formatTimestamp(cue.end, '.') })}`}
                      onBlur={(e) => {
                        const v = parseTimestamp(e.target.value);
                        if (v === null) e.target.value = formatTimestamp(cue.end, '.');
                        else if (Math.abs(v - cue.end) > 0.0005) edit(cue.id, { end: v });
                      }}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') e.currentTarget.blur();
                        if (e.key === 'Escape') {
                          e.currentTarget.value = formatTimestamp(cue.end, '.');
                          e.currentTarget.blur();
                        }
                      }}
                    />
                    <span className="text-xs tabular-nums" style={{ color: 'var(--muted)' }}>
                      {(cue.end - cue.start).toFixed(2)}s
                    </span>
                  </div>
                  <AutoTextarea
                    id={`cue-text-${cue.id}`}
                    className="cue-text"
                    dir={dir}
                    value={shown}
                    style={{ fontSize: `${Math.max(14, fontSize - 1)}px` }}
                    resizeKey={`${fontSize}:${dir}`}
                    aria-label={`${t('Cue text')} ${i + 1}`}
                    spellCheck={false}
                    onChange={(val) => edit(cue.id, { text: val.replace(/\r\n/g, '\n') })}
                    onKeyDown={(e) => {
                      if (e.key === 'Escape') e.currentTarget.blur();
                    }}
                  />
                  <div className="cue-foot">
                    <button type="button" className="mini-btn" onClick={() => insertAfter(i)}>
                      <IconPlus size={12} />
                      {t('Insert cue after')}
                    </button>
                    <button type="button" className="mini-btn danger" onClick={() => remove(i)}>
                      <IconTrash size={12} />
                      {t('Delete cue')}
                    </button>
                  </div>
                </div>
              </div>
            );
          })}
        </div>
      )}

      <ConfirmDialog
        open={confirmRegen}
        title={t('Regenerate cues?')}
        body={t('Your manual subtitle edits will be replaced by cues generated from the current transcript.')}
        confirmLabel={t('Regenerate')}
        onCancel={() => setConfirmRegen(false)}
        onConfirm={regenerate}
      />
    </div>
  );
}
