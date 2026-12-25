// Transcript editor: paragraph-structured, word-timed segment list with inline editing, speaker labels, split/merge,
// find & replace, and non-destructive Persian display options. Every edit updates the project (autosaved by the page).

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { Project, Segment } from '../lib/types';
import { useT } from '../lib/i18n';
import { useSettings, setSettings } from '../lib/settings';
import { applyTextStyle, detectTextDirection } from '../lib/text/persian';
import { redistributeWords, revertSegment } from '../lib/text/segment';
import { formatClock, uid } from '../lib/util';
import { AutoTextarea } from './AutoTextarea';
import { toast } from './Toasts';
import { IconCopy, IconMerge, IconPencil, IconPlay, IconRefresh, IconSearch, IconX } from './Icons';

export interface TranscriptEditorProps {
  project: Project;
  onChange: (next: Project) => void;
  activeTime: number;
  onSeek: (t: number, play?: boolean) => void;
  playing: boolean;
}

export function TranscriptEditor({ project, onChange, activeTime, onSeek, playing }: TranscriptEditorProps) {
  const t = useT();
  const settings = useSettings();
  const segments = project.segments;
  const styleOpts = { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits };
  const style = useCallback((s: string) => applyTextStyle(s, styleOpts), [styleOpts.normalizePersian, styleOpts.persianDigits]);
  const fontSize = settings.editorFontSize || 16;

  const [speakerFor, setSpeakerFor] = useState<string | null>(null);
  const [findOpen, setFindOpen] = useState(false);
  const [findText, setFindText] = useState('');
  const [replaceText, setReplaceText] = useState('');
  const cursorRef = useRef<Map<string, number>>(new Map());
  const rowRefs = useRef<Map<string, HTMLDivElement>>(new Map());

  const activeIdx = useMemo(() => {
    if (!segments.length) return -1;
    for (let i = segments.length - 1; i >= 0; i--) {
      if (activeTime >= segments[i].start && activeTime < segments[i].end) return i;
    }
    return -1;
  }, [segments, activeTime]);
  const activeId = activeIdx >= 0 ? segments[activeIdx].id : null;

  // Follow along while playing: keep the active segment visible.
  const lastActive = useRef<string | null>(null);
  useEffect(() => {
    if (!activeId || !playing || activeId === lastActive.current) {
      lastActive.current = activeId;
      return;
    }
    lastActive.current = activeId;
    const el = rowRefs.current.get(activeId);
    if (el) el.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }, [activeId, playing]);

  const speakers = useMemo(() => [...new Set(segments.map((s) => s.speaker).filter((s): s is string => Boolean(s)))], [segments]);

  const commit = (segs: Segment[], extra: Partial<Project> = {}) => {
    onChange({ ...project, ...extra, segments: segs, updatedAt: Date.now() });
  };

  const setSeg = (idx: number, next: Segment) => {
    const copy = segments.slice();
    copy[idx] = next;
    commit(copy);
  };

  const origStyled = (seg: Segment) => style(seg.originalText);

  const onTextChange = (idx: number, raw: string) => {
    const seg = segments[idx];
    const text = raw.replace(/\r\n/g, '\n');
    const isEdited = text.trim() !== origStyled(seg).trim();
    if (!isEdited) {
      setSeg(idx, { ...seg, text: seg.originalText, edited: false, words: seg.words, timing: seg.timing === 'approx' && seg.text !== seg.originalText ? seg.timing : seg.timing, refined: seg.refined });
      return;
    }
    setSeg(idx, {
      ...seg,
      text,
      edited: true,
      words: redistributeWords(text, seg.start, Math.max(seg.end, seg.start + 0.2)),
      timing: 'approx',
    });
  };

  const onTextBlur = (idx: number, raw: string) => {
    const seg = segments[idx];
    const clean = raw.replace(/[ \t]+/g, ' ').trim();
    const isEdited = clean !== origStyled(seg).trim();
    if (!isEdited) {
      if (seg.text !== seg.originalText || seg.edited) setSeg(idx, revertSegment({ ...seg, text: seg.originalText, edited: false }));
      return;
    }
    if (clean !== raw || !seg.edited) {
      setSeg(idx, { ...seg, text: clean, edited: true, words: redistributeWords(clean, seg.start, Math.max(seg.end, seg.start + 0.2)), timing: 'approx' });
    }
  };

  const restore = (idx: number) => {
    setSeg(idx, revertSegment(segments[idx]));
    toast(t('Original text restored'), 'info');
  };

  const split = (idx: number) => {
    const seg = segments[idx];
    const shown = style(seg.text);
    const pos = cursorRef.current.get(seg.id) ?? Math.floor(shown.length / 2);
    const before = shown.slice(0, pos).trimEnd();
    const after = shown.slice(pos).trimStart();
    if (!before || !after) {
      toast(t('Split at cursor'), 'info');
      return;
    }
    const ratio = before.length / (before.length + after.length);
    const mid = seg.start + (seg.end - seg.start) * ratio;
    const a: Segment = {
      ...seg,
      text: before,
      end: mid,
      words: redistributeWords(before, seg.start, mid),
      edited: true,
      originalText: before,
      originalStart: seg.start,
      originalEnd: mid,
      timing: 'approx',
      refined: undefined,
    };
    const b: Segment = {
      ...seg,
      id: uid('seg'),
      text: after,
      start: mid,
      words: redistributeWords(after, mid, Math.max(seg.end, mid + 0.2)),
      edited: true,
      originalText: after,
      originalStart: mid,
      originalEnd: seg.end,
      timing: 'approx',
      paraBreakBefore: false,
      refined: undefined,
    };
    const copy = segments.slice();
    copy.splice(idx, 1, a, b);
    commit(copy);
  };

  const merge = (idx: number) => {
    const a = segments[idx];
    const b = segments[idx + 1];
    if (!b) return;
    const text = `${a.text.trim()} ${b.text.trim()}`.trim();
    const originalText = `${a.originalText} ${b.originalText}`.trim();
    const edited = text !== originalText;
    const merged: Segment = {
      ...a,
      text,
      end: b.end,
      words: redistributeWords(text, a.start, b.end),
      edited,
      originalText,
      originalStart: a.originalStart,
      originalEnd: b.originalEnd,
      timing: edited ? 'approx' : 'exact',
      refined: undefined,
    };
    const copy = segments.slice();
    copy.splice(idx, 2, merged);
    commit(copy);
  };

  const togglePara = (idx: number) => {
    const seg = segments[idx];
    setSeg(idx, { ...seg, paraBreakBefore: seg.paraBreakBefore === false });
  };

  const commitSpeaker = (idx: number, value: string) => {
    const v = value.trim();
    const seg = segments[idx];
    const next: Segment = { ...seg };
    if (v) next.speaker = v;
    else delete next.speaker;
    setSeg(idx, next);
    setSpeakerFor(null);
  };

  const replaceAll = () => {
    if (!findText) {
      toast(t('Nothing to replace'), 'info');
      return;
    }
    let count = 0;
    const needle = findText;
    const copy = segments.map((seg) => {
      const shown = style(seg.text);
      if (!shown.includes(needle)) return seg;
      const parts = shown.split(needle);
      count += parts.length - 1;
      const text = parts.join(replaceText);
      const isEdited = text.trim() !== origStyled(seg).trim();
      return {
        ...seg,
        text,
        edited: isEdited,
        words: isEdited ? redistributeWords(text, seg.start, Math.max(seg.end, seg.start + 0.2)) : seg.words,
        timing: isEdited ? ('approx' as const) : seg.timing,
      };
    });
    if (count === 0) {
      toast(t('Nothing to replace'), 'info');
      return;
    }
    commit(copy);
    toast(t('Replaced {n} occurrence(s)', { n: count }), 'success');
  };

  if (!segments.length) {
    return (
      <div className="card">
        <div className="empty">
          <div className="empty-icon">
            <IconPencil size={20} />
          </div>
          <h3>{t('No speech recognized')}</h3>
          <p style={{ maxWidth: '46ch' }}>{project.transcribed ? t('The recording or file did not contain recognizable speech. Try a different language or model, or check the audio level.') : t('No transcript text yet.')}</p>
        </div>
      </div>
    );
  }

  const editedCount = segments.filter((s) => s.edited).length;

  return (
    <div className="card" style={{ overflow: 'visible' }}>
      <div className="editor-toolstrip">
        <Button1 onClick={() => setSettings({ editorFontSize: Math.max(13, fontSize - 1) })} label="A−" title={t('Editor font size')} />
        <span className="text-xs tabular-nums" style={{ color: 'var(--muted)', minWidth: 34, textAlign: 'center' }}>
          {fontSize}px
        </span>
        <Button1 onClick={() => setSettings({ editorFontSize: Math.min(26, fontSize + 1) })} label="A+" title={t('Editor font size')} />
        <span style={{ width: 1, height: 20, background: 'var(--line)' }} />
        <button
          type="button"
          className="mini-btn"
          aria-pressed={settings.showTimestamps}
          onClick={() => setSettings({ showTimestamps: !settings.showTimestamps })}
          style={settings.showTimestamps ? { background: 'var(--accent-soft)', color: 'var(--accent-soft-ink)' } : undefined}
          title={t('Timestamps shown in the editor')}
        >
          {t('Show timestamps')}
        </button>
        <button
          type="button"
          className="mini-btn"
          aria-expanded={findOpen}
          onClick={() => setFindOpen((v) => !v)}
          style={findOpen ? { background: 'var(--accent-soft)', color: 'var(--accent-soft-ink)' } : undefined}
        >
          <IconSearch size={13} />
          {t('Find & replace')}
        </button>
        <span className="ms-auto text-xs" style={{ color: 'var(--muted)' }}>
          {segments.length} · {settings.uiLang === 'fa' && settings.persianDigits ? toFa(editedCount) : editedCount} {t('Edited')}
        </span>
      </div>

      {findOpen && (
        <div className="flex flex-wrap items-center gap-2 px-3.5 py-2.5" style={{ borderBottom: '1px solid var(--line)', background: 'var(--surface-2)' }}>
          <input
            className="input"
            style={{ maxWidth: 210, height: 32 }}
            placeholder={t('Find…')}
            value={findText}
            onChange={(e) => setFindText(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') replaceAll();
            }}
            aria-label={t('Find…')}
          />
          <input
            className="input"
            style={{ maxWidth: 210, height: 32 }}
            placeholder={t('Replace with…')}
            value={replaceText}
            onChange={(e) => setReplaceText(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') replaceAll();
            }}
            aria-label={t('Replace with…')}
          />
          <button type="button" className="btn btn-secondary btn-sm" onClick={replaceAll}>
            {t('Replace all')}
          </button>
          <button type="button" className="btn btn-ghost btn-icon btn-sm ms-auto" aria-label={t('Close')} onClick={() => setFindOpen(false)}>
            <IconX size={14} />
          </button>
        </div>
      )}

      <div className="segment-list">
        {segments.map((seg, i) => {
          const shown = style(seg.text);
          const dir = detectTextDirection(shown);
          const isActive = seg.id === activeId;
          const isPara = i === 0 || seg.paraBreakBefore !== false;
          const canRestore = seg.originalText !== seg.text || seg.edited || Boolean(seg.refined);
          return (
            <div
              key={seg.id}
              ref={(el) => {
                if (el) rowRefs.current.set(seg.id, el);
                else rowRefs.current.delete(seg.id);
              }}
              className={`segment-row${isActive ? ' active' : ''}${isPara && i > 0 ? ' para-start' : ''}`}
            >
              <div className="segment-side">
                <button
                  type="button"
                  className="segment-time segment-time-btn"
                  onClick={() => onSeek(seg.start, true)}
                  title={`${t('Play')} — ${formatClock(seg.start, { tenths: true })}`}
                  aria-label={t('Segment {n}, {a} to {b}', { n: i + 1, a: formatClock(seg.start), b: formatClock(seg.end) })}
                >
                  {formatClock(seg.start)}
                </button>
                {settings.showTimestamps && <span className="segment-time" style={{ color: 'var(--faint)' }}>{formatClock(seg.end)}</span>}
                <div className="segment-flags">
                  {seg.edited && (
                    <span className="flag flag-edited" title={t('Edited (protected from refinement)')}>
                      {t('Edited')}
                    </span>
                  )}
                  {seg.refined && (
                    <span className="flag flag-refined" title={t('Refined')}>
                      {t('refined')}
                    </span>
                  )}
                  {seg.timing === 'approx' && (
                    <span className="flag flag-approx" title={t('approx. timing')}>
                      ≈
                    </span>
                  )}
                </div>
              </div>
              <div className="segment-main">
                {speakerFor === seg.id ? (
                  <div className="mb-1 flex items-center gap-1.5">
                    <input
                      className="input"
                      style={{ maxWidth: 190, height: 28, fontSize: 12.5 }}
                      autoFocus
                      list="goftar-speakers"
                      placeholder={t('Speaker name…')}
                      defaultValue={seg.speaker ?? ''}
                      onBlur={(e) => commitSpeaker(i, e.currentTarget.value)}
                      onKeyDown={(e) => {
                        if (e.key === 'Enter') commitSpeaker(i, e.currentTarget.value);
                        if (e.key === 'Escape') setSpeakerFor(null);
                      }}
                    />
                    <datalist id="goftar-speakers">
                      {speakers.map((s) => (
                        <option key={s} value={s} />
                      ))}
                    </datalist>
                    <button type="button" className="mini-btn" onClick={() => commitSpeaker(i, '')} title={t('Clear speaker')}>
                      {t('Clear speaker')}
                    </button>
                  </div>
                ) : (
                  seg.speaker && (
                    <button type="button" className="speaker-chip mb-1" onClick={() => setSpeakerFor(seg.id)} title={t('Speaker')}>
                      {seg.speaker}
                    </button>
                  )
                )}
                <AutoTextarea
                  className="segment-text"
                  dir={dir}
                  value={shown}
                  style={{ fontSize: `${fontSize}px` }}
                  resizeKey={`${fontSize}:${dir}`}
                  aria-label={t('Edit text of segment {n}', { n: i + 1 })}
                  spellCheck={false}
                  onChange={(val) => onTextChange(i, val)}
                  onBlur={(e) => onTextBlur(i, e.target.value)}
                  onSelect={(e) => cursorRef.current.set(seg.id, e.currentTarget.selectionStart ?? 0)}
                  onKeyDown={(e) => {
                    if (e.key === 'Escape') e.currentTarget.blur();
                  }}
                />
                <div className={`segment-foot${isActive || seg.edited || seg.speaker ? ' show' : ''}`}>
                  <button type="button" className="mini-btn" onClick={() => onSeek(seg.start, true)}>
                    <IconPlay size={11} />
                    {t('Play')}
                  </button>
                  <button type="button" className="mini-btn" onClick={() => setSpeakerFor(seg.id)}>
                    <IconPencil size={11} />
                    {seg.speaker ? t('Speaker') : '+ ' + t('Speaker')}
                  </button>
                  <button type="button" className="mini-btn" onClick={() => split(i)}>
                    {t('Split at cursor')}
                  </button>
                  {i < segments.length - 1 && (
                    <button type="button" className="mini-btn" onClick={() => merge(i)} title={t('Merge with next')}>
                      <IconMerge size={12} />
                      {t('Merge with next')}
                    </button>
                  )}
                  {i > 0 && (
                    <button type="button" className="mini-btn" onClick={() => togglePara(i)} aria-pressed={!isPara} title={t('New paragraph')}>
                      ¶ {t('New paragraph')}
                    </button>
                  )}
                  {canRestore && (
                    <button type="button" className="mini-btn" onClick={() => restore(i)} title={t('Restore original')}>
                      <IconRefresh size={11} />
                      {t('Restore original')}
                    </button>
                  )}
                  <button
                    type="button"
                    className="mini-btn"
                    title={t('Copy')}
                    onClick={async () => {
                      try {
                        await navigator.clipboard.writeText(shown);
                        toast(t('Copied'), 'success');
                      } catch {
                        /* ignore */
                      }
                    }}
                  >
                    <IconCopy size={11} />
                  </button>
                </div>
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}

function Button1({ onClick, label, title }: { onClick: () => void; label: string; title: string }) {
  return (
    <button type="button" className="mini-btn" onClick={onClick} title={title} style={{ fontWeight: 700, fontSize: 12.5 }}>
      {label}
    </button>
  );
}

function toFa(n: number): string {
  return String(n).replace(/[0-9]/g, (d) => '۰۱۲۳۴۵۶۷۸۹'[Number(d)]);
}
