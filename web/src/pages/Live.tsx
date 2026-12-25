// Live microphone page: setup → recording (waveform, level meter, timer, live paragraphs) → finished result.

import { useEffect, useMemo, useRef, useState } from 'react';
import { useT } from '../lib/i18n';
import { useInstalledModels, useLiveState } from '../lib/hooks';
import { getSettings, useSettings, setSettings } from '../lib/settings';
import { liveController, type LiveResult } from '../lib/asr/live';
import { asrService } from '../lib/asr/service';
import { languageName, modelById, modelForLanguage, ALL_LANGUAGES, normLang } from '../lib/models/catalog';
import { BUNDLED_PREVIEW_MODELS } from '../lib/models/store';
import { putProject, mediaKeyFor, saveMediaToOpfs } from '../lib/projects/store';
import { refreshProjects } from '../lib/hooks';
import { navigate } from '../lib/router';
import { countWords } from '../lib/text/segment';
import { detectTextDirection, applyTextStyle } from '../lib/text/persian';
import { wordsText } from '../lib/text/segment';
import { downloadBlob, formatBytes, formatClock, sanitizeFileName, uid } from '../lib/util';
import type { AsrWord } from '../lib/engine/protocol';
import type { Project } from '../lib/types';
import { toast } from '../components/Toasts';
import { Button, ConfirmDialog, Segmented, Spinner, Switch } from '../components/ui';
import {
  IconAlert,
  IconCheck,
  IconDownload,
  IconFileText,
  IconGlobe,
  IconInfo,
  IconMic,
  IconPause,
  IconPlay,
  IconSparkles,
  IconStop,
  IconTrash,
} from '../components/Icons';

const BAR_COUNT = 72;

function friendlyMicError(message: string, t: (k: string) => string): string {
  if (/denied|not allowed|permission|dismissed/i.test(message)) {
    return t('Microphone access was denied. Allow microphone access for this site in your browser settings, then try again.');
  }
  if (/not found|no device|devices.*not found|requested device/i.test(message)) {
    return t('No microphone was found. Connect an input device and try again.');
  }
  return message;
}

function renderWords(words: AsrWord[]): string {
  return wordsText(words.map((w) => ({ text: w.text, join: w.join })));
}

// Each finished recording is saved once per page session: leaving the Live page and coming back shows the same
// result (and its saved project) instead of creating a duplicate project on every visit.
const savedRecordings = new WeakMap<LiveResult, string>();

export function LivePage() {
  const t = useT();
  const settings = useSettings();
  const live = useLiveState();
  const installed = useInstalledModels();
  const [confirmDiscard, setConfirmDiscard] = useState(false);
  const [available, setAvailable] = useState<{ ids: string[]; codes: string[] }>({ ids: [], codes: [] });
  const [mode, setMode] = useState<'auto' | 'manual'>(settings.autoDetectLanguage ? 'auto' : 'manual');
  const [manualLang, setManualLang] = useState<string>('fa');
  const [hints, setHints] = useState('');
  const [savedId, setSavedId] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const savedResultRef = useRef<LiveResult | null>(null);

  // Which languages/models are usable right now (installed + bundled preview packs).
  useEffect(() => {
    let alive = true;
    const refresh = () => {
      void asrService.availableModels().then((a) => {
        if (!alive) return;
        setAvailable({ ids: a.ids, codes: a.codes });
        if (a.codes.length && !a.codes.some((c) => normLang(c) === normLang(manualLang))) {
          const fa = a.codes.find((c) => normLang(c) === 'fa');
          setManualLang(fa ?? a.codes[0]);
        }
      });
    };
    refresh();
    // Re-check when packs are installed/uninstalled on another page.
    const timer = setInterval(refresh, 1500);
    return () => {
      alive = false;
      clearInterval(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [installed.length]);

  // On first load pick Persian when available (the app is Persian-first).
  useEffect(() => {
    if (available.codes.length) {
      setManualLang((cur) => {
        if (available.codes.some((c) => normLang(c) === normLang(cur))) return cur;
        return available.codes.find((c) => normLang(c) === 'fa') ?? available.codes[0];
      });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [available.codes.join(',')]);

  // Prefill hints from settings.lastLiveHints? Keep simple: hints reset per recording, starting blank.
  const busy = live.status === 'listening' || live.status === 'paused' || live.status === 'stopping' || live.status === 'refining';
  const result = live.status === 'done' ? liveController.getResult() : null;

  // When a recording finishes, save it as a project automatically (once) so nothing is lost on navigation.
  useEffect(() => {
    if (live.status !== 'done') return;
    const res = liveController.getResult();
    if (!res || savedResultRef.current === res) return;
    savedResultRef.current = res;
    const already = savedRecordings.get(res);
    if (already) {
      setSavedId(already);
      return;
    }
    setSaving(true);
    void (async () => {
      try {
        const now = new Date();
        const stamp = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')} ${String(now.getHours()).padStart(2, '0')}-${String(now.getMinutes()).padStart(2, '0')}`;
        const name = `Live recording ${stamp}`;
        const wavName = `${sanitizeFileName(name)}.wav`;
        const s = getSettings();
        const id = uid('prj');
        const project: Project = {
          schema: 1,
          id,
          name,
          createdAt: now.getTime(),
          updatedAt: now.getTime(),
          status: 'ready',
          source: {
            kind: 'recording',
            name: wavName,
            mimeType: 'audio/wav',
            size: res.wav.size,
            duration: res.duration,
            persisted: false,
            container: 'WAV',
          },
          language: res.language,
          config: { modelId: res.modelId, quality: res.quality, hints: res.hints },
          segments: res.segments,
          originalSegments: res.originalSegments,
          transcribed: true,
          refined: Boolean(res.refined),
          cues: null,
          cueSettings: { ...s.cue },
          offset: 0,
          stats: {
            words: countWords(res.segments),
            duration: res.duration,
            rtf: res.rtf || undefined,
            inferenceMs: res.inferenceMs || undefined,
          },
        };
        if (s.keepSourceMedia) {
          const key = mediaKeyFor(id, wavName);
          const saved = await saveMediaToOpfs(key, res.wav);
          if (saved.persisted) {
            project.source.persisted = true;
            project.source.mediaKey = key;
          }
        }
        await putProject(project);
        await refreshProjects();
        savedRecordings.set(res, id);
        setSavedId(id);
      } catch (err) {
        toast(t('Something went wrong') + ': ' + (err instanceof Error ? err.message : String(err)), 'error');
      } finally {
        setSaving(false);
      }
    })();
  }, [live.status, t]);

  const start = () => {
    setSavedId(null);
    const auto = mode === 'auto';
    let modelId: string | undefined;
    let lang: string | undefined;
    if (!auto) {
      const hit = modelForLanguage(manualLang);
      if (!hit) {
        toast(t('No TinyASR model supports this language yet. Install a pack on the Models page.'), 'warn');
        return;
      }
      modelId = hit.model.id;
      lang = hit.lang;
    }
    void liveController.start({ settings: getSettings(), auto, modelId, lang, hints: hints.trim() || undefined });
  };

  const discard = () => {
    setConfirmDiscard(false);
    void liveController.discard();
  };

  const again = () => {
    savedResultRef.current = null;
    setSavedId(null);
    liveController.reset();
  };

  const manualModel = modelForLanguage(manualLang)?.model;

  // Group the language list by model for a readable picker.
  const langOptions = useMemo(() => {
    const codes = available.codes.length ? available.codes : [];
    return codes
      .map((code) => ({ code, label: languageName(code, settings.uiLang) }))
      .sort((a, b) => a.label.localeCompare(b.label, settings.uiLang === 'fa' ? 'fa' : 'en'));
  }, [available.codes, settings.uiLang]);

  const fmt = (n: number) => (settings.uiLang === 'fa' && settings.persianDigits ? String(n).replace(/[0-9]/g, (d) => '۰۱۲۳۴۵۶۷۸۹'[Number(d)]) : String(n));

  // ---- Done view ------------------------------------------------------------------------------------------------
  if (live.status === 'done' && result) {
    const dur = result.duration;
    const changed = result.refined?.changed ?? 0;
    const hasText = result.segments.length > 0;
    return (
      <div className="page live-page" style={{ maxWidth: 900 }}>
        <div className="page-head">
          <div>
            <div className="eyebrow">{t('Live')}</div>
            <h1 className="page-title">{t('Recording finished')}</h1>
          </div>
        </div>

        <div className="card card-pad grid gap-4" data-state="done">
          <div className="flex flex-wrap items-center gap-2">
            <span className="badge badge-good">
              <IconCheck size={13} /> {t('Done')}
            </span>
            <span className="badge">{formatClock(dur)}</span>
            <span className="badge">
              <IconGlobe size={12} /> {languageName(result.language.asr || result.language.code, settings.uiLang)}
              {result.language.mode === 'auto' && result.language.confidence ? ` · ${Math.round(result.language.confidence * 100)}%` : ''}
            </span>
            {result.modelId && <span className="badge">{modelById(result.modelId)?.nameEn ?? result.modelId}</span>}
            {result.refined && (
              <span className="badge badge-accent">
                <IconSparkles size={12} />
                {result.refined.changed > 0
                  ? t('Second pass: {n} segment(s) updated in {s} s', { n: fmt(result.refined.changed), s: (result.refined.ms / 1000).toFixed(1) })
                  : t('Second pass found no changes.')}
              </span>
            )}
            {dur < 0.8 && hasText && <span className="badge badge-warn">{t('Recording is very short. Speak a little longer for a better result.')}</span>}
          </div>

          {live.notice && (
            <div className="callout callout-warn">
              <IconInfo size={15} />
              <span>{live.notice}</span>
            </div>
          )}

          {hasText ? (
            <div className="live-text" style={{ maxHeight: 380, overflowY: 'auto' }}>
              {result.segments.map((seg, i) => {
                const text = applyTextStyle(seg.text, { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits });
                return (
                  <p key={seg.id} dir={detectTextDirection(text)} style={{ marginBottom: i === result.segments.length - 1 ? 0 : '0.65em' }}>
                    {text}
                    {seg.refined && (
                      <span className="flag flag-refined" style={{ marginInlineStart: 6, verticalAlign: 'middle' }}>
                        {t('refined')}
                      </span>
                    )}
                  </p>
                );
              })}
            </div>
          ) : (
            <div className="callout">
              <IconInfo size={15} />
              <span>{t('No speech recognized')}. {t('The recording or file did not contain recognizable speech. Try a different language or model, or check the audio level.')}</span>
            </div>
          )}

          {savedId ? (
            <div className="callout callout-good">
              <IconCheck size={15} />
              <span>
                {saving ? t('Saving…') : t('Transcript saved to Projects.')}
                {result.refined && changed > 0
                  ? ` ${t('Second pass: {n} segment(s) updated in {s} s', { n: fmt(changed), s: ((result.refined.ms ?? 0) / 1000).toFixed(1) })}`
                  : ''}
              </span>
            </div>
          ) : null}

          <div className="flex flex-wrap gap-2">
            <Button
              variant="primary"
              disabled={!savedId}
              onClick={() => {
                if (savedId) navigate(`/project/${encodeURIComponent(savedId)}`);
              }}
            >
              <IconFileText size={15} />
              {t('Open transcript')}
            </Button>
            <Button variant="secondary" onClick={() => downloadBlob(result.wav, `${sanitizeFileName('live-recording')}.wav`)}>
              <IconDownload size={15} />
              {t('Download recording (WAV)')} · {formatBytes(result.wav.size)}
            </Button>
            <Button variant="ghost" onClick={again}>
              <IconMic size={15} />
              {t('Record again')}
            </Button>
          </div>
        </div>
      </div>
    );
  }

  // ---- Setup / recording view -----------------------------------------------------------------------------------
  const levels = live.levels.length ? live.levels : new Array(BAR_COUNT).fill(0);
  const bars = levels.slice(-BAR_COUNT);
  const shownParas = live.paras.map(renderWords).filter(Boolean);
  const openText = renderWords(live.open);
  const tailText = renderWords(live.tail);
  const hasLiveText = shownParas.length > 0 || openText || tailText;
  const styleOpts = { normalizePersian: settings.normalizePersianDisplay, persianDigits: settings.persianDigits };

  return (
    <div className="page live-page" style={{ maxWidth: 1040 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Live')}</div>
          <h1 className="page-title">{t('Live microphone')}</h1>
          <p className="page-sub">{t('Speak naturally. Text appears as you talk and is refined when you stop.')}</p>
        </div>
      </div>

      <div className="live-layout">
        <div className="live-main">
          <section
            className={`live-stage${live.status === 'listening' ? ' is-live' : ''}${live.status === 'paused' ? ' is-paused' : ''}${live.status === 'starting' || live.status === 'stopping' || live.status === 'refining' ? ' is-processing' : ''}`}
            aria-live="polite"
            data-state={live.status}
          >
            <div className="live-stage-head">
              <div className="live-status-group">
                {live.status === 'starting' ? (
                  <>
                    <Spinner size={15} />
                    <span className="badge badge-accent">{t('Preparing model…')}</span>
                  </>
                ) : live.status === 'listening' ? (
                  <>
                    <span className="rec-dot" aria-hidden="true" />
                    <span className="badge badge-accent">{live.level > 0.02 ? t('Listening: speak now') : t('Listening…')}</span>
                  </>
                ) : live.status === 'paused' ? (
                  <span className="badge badge-warn">{t('Paused')}</span>
                ) : live.status === 'stopping' ? (
                  <span className="badge badge-accent">
                    <Spinner size={12} /> {t('Finishing…')}
                  </span>
                ) : live.status === 'refining' ? (
                  <span className="badge badge-accent">
                    <IconSparkles size={12} /> {t('Refining transcript…')}
                  </span>
                ) : live.status === 'error' ? (
                  <span className="badge badge-bad">{t('Error')}</span>
                ) : (
                  <span className="badge">{t('Ready')}</span>
                )}

                {live.status !== 'idle' && live.status !== 'error' && (
                  <span className="badge" aria-label={t('Elapsed')}>
                    {formatClock(live.elapsedSec, { tenths: true })}
                  </span>
                )}
                {(live.status === 'listening' || live.status === 'paused' || live.status === 'stopping' || live.status === 'refining') && live.language && (
                  <span className="badge">
                    <IconGlobe size={12} />
                    {languageName(live.language, settings.uiLang)}
                    {live.modelId ? ` · ${modelById(live.modelId)?.nameEn ?? live.modelId}` : ''}
                  </span>
                )}
                {live.auto && live.lid && (live.status === 'listening' || live.status === 'paused') && (
                  <span className={`badge ${live.lid.sure ? 'badge-good' : ''}`} title={live.lid.top.map((c) => `${c.lang} ${(c.p * 100).toFixed(0)}%`).join(' · ')}>
                    {live.lid.top[0] ? `${languageName(live.lid.top[0].lang, settings.uiLang)} ${Math.round(live.lid.top[0].p * 100)}%` : ''}
                    {' · '}
                    {live.lid.sure ? t('confirmed') : t('not sure yet')}
                  </span>
                )}
              </div>
              <span className="timer" aria-live="off">
                {formatClock(live.status === 'idle' || live.status === 'error' || live.status === 'starting' ? 0 : live.elapsedSec)}
              </span>
            </div>

            <div className="waveform" aria-hidden="true" data-state={live.status}>
              {live.status === 'idle' || live.status === 'error' ? (
                Array.from({ length: BAR_COUNT }).map((_, i) => (
                  <span key={i} style={{ height: 4 + 10 * Math.abs(Math.sin(i / 6)) * Math.abs(Math.cos(i / 11)), opacity: 0.22 }} />
                ))
              ) : live.status === 'paused' || live.status === 'stopping' || live.status === 'refining' ? (
                Array.from({ length: BAR_COUNT }).map((_, i) => (
                  <span key={i} style={{ height: 4 + 5 * Math.abs(Math.sin(i / 7)) * Math.abs(Math.cos(i / 13)) }} />
                ))
              ) : (
                Array.from({ length: BAR_COUNT }).map((_, i) => {
                  const v = bars[i] ?? 0;
                  const h = Math.max(3, Math.min(64, Math.sqrt(v) * 70));
                  return <span key={i} style={{ height: h, opacity: 0.35 + 0.65 * Math.min(1, v * 4) }} />;
                })
              )}
            </div>

            <div className="live-level">
              <div className="live-level-head">
                <span>{t('Input level')}</span>
                <span className="tabular-nums">
                  {live.status === 'listening' || live.status === 'paused' ? `${live.dbfs.toFixed(0)} dBFS` : t('No signal')}
                </span>
              </div>
              <div className="level-meter" role="meter" aria-label={t('Input level')} aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(live.level * 100)}>
                <div style={{ width: `${Math.round(Math.min(1, live.level) * 100)}%` }} />
              </div>
            </div>

            {(live.notice || live.status === 'starting') && (
              <div className="callout callout-accent" role="status">
                <IconInfo size={15} />
                <span>{live.status === 'starting' ? live.notice || t('Waiting for the microphone…') : live.notice}</span>
              </div>
            )}
            {live.status === 'error' && (
              <div className="callout callout-bad" role="alert">
                <IconAlert size={16} />
                <span>{friendlyMicError(live.error || t('Something went wrong'), t)}</span>
              </div>
            )}

            <div className="live-controls">
              {(live.status === 'idle' || live.status === 'error') && (
                <Button variant="record" size="lg" onClick={start} disabled={available.codes.length === 0}>
                  <IconMic size={18} />
                  {t('Start recording')}
                </Button>
              )}
              {live.status === 'starting' && (
                <Button variant="secondary" size="lg" onClick={() => liveController.cancelStart()}>
                  {t('Cancel')}
                </Button>
              )}
              {live.status === 'listening' && (
                <>
                  <Button variant="danger" size="lg" onClick={() => void liveController.stop()}>
                    <IconStop size={16} />
                    {t('Stop')}
                  </Button>
                  <Button variant="secondary" size="lg" onClick={() => void liveController.pause()}>
                    <IconPause size={16} />
                    {t('Pause')}
                  </Button>
                  <Button variant="ghost" size="lg" onClick={() => setConfirmDiscard(true)}>
                    <IconTrash size={16} />
                    {t('Discard')}
                  </Button>
                </>
              )}
              {live.status === 'paused' && (
                <>
                  <Button variant="primary" size="lg" onClick={() => void liveController.resume()}>
                    <IconPlay size={16} />
                    {t('Resume')}
                  </Button>
                  <Button variant="danger" size="lg" onClick={() => void liveController.stop()}>
                    <IconStop size={16} />
                    {t('Stop')}
                  </Button>
                  <Button variant="ghost" size="lg" onClick={() => setConfirmDiscard(true)}>
                    <IconTrash size={16} />
                    {t('Discard')}
                  </Button>
                </>
              )}
              {live.status === 'stopping' && (
                <Button variant="secondary" size="lg" loading>
                  {t('Finishing…')}
                </Button>
              )}
              {live.status === 'refining' && (
                <Button variant="secondary" size="lg" loading>
                  {t('Refining transcript…')}
                </Button>
              )}
            </div>
            {(live.status === 'idle' || live.status === 'error' || live.status === 'starting') && available.codes.length === 0 && (
              <div className="callout callout-warn">
                <IconAlert size={15} />
                <span>
                  {t('No language models are available. Install a model on the Models page first.')}{' '}
                  <a href="#/models" style={{ textDecoration: 'underline' }}>
                    {t('Models')}
                  </a>
                </span>
              </div>
            )}
          </section>

          <section className="live-text" aria-label={t('Live text')} aria-live="polite">
            {hasLiveText ? (
              <div dir="auto">
                {shownParas.map((p, i) => (
                  <p key={i} dir={detectTextDirection(applyTextStyle(p, styleOpts))} style={{ marginBottom: '0.55em' }}>
                    {applyTextStyle(p, styleOpts)}
                  </p>
                ))}
                {(openText || tailText) && (
                  <p dir={detectTextDirection(applyTextStyle(openText + ' ' + tailText, styleOpts))}>
                    <span className="open">{applyTextStyle(openText, styleOpts)}</span>
                    {openText && tailText ? ' ' : ''}
                    <span className="tail">{applyTextStyle(tailText, styleOpts)}</span>
                  </p>
                )}
              </div>
            ) : (
              <span style={{ color: 'var(--muted)' }}>
                {live.status === 'listening' ? t('Your words appear here as you speak.') : t('Live text')}
              </span>
            )}
          </section>
        </div>

        <aside className="card card-pad live-options" aria-label={t('Transcription options')}>
          <div>
            <div className="field-label">{t('Listening language')}</div>
            <Segmented
              ariaLabel={t('Listening language')}
              value={mode}
              onChange={(v) => {
                setMode(v);
                setSettings({ autoDetectLanguage: v === 'auto' });
              }}
              options={[
                { value: 'auto', label: t('Auto-detect language') },
                { value: 'manual', label: t('Manual') },
              ]}
              small
            />
            {mode === 'manual' && (
              <div className="mt-2.5">
                <select
                  className="select"
                  aria-label={t('Manual')}
                  value={manualLang}
                  disabled={busy || live.status === 'starting'}
                  onChange={(e) => setManualLang(e.target.value)}
                >
                  {langOptions.map((o) => (
                    <option key={o.code} value={o.code}>
                      {o.label}
                    </option>
                  ))}
                </select>
                {manualModel && (
                  <div className="field-hint">
                    {t('Model: {name}', { name: manualModel.nameEn })} · {manualModel.langs.length} {t('languages')}
                    {!available.ids.includes(manualModel.id) ? ` · ${t('will be downloaded on first use')}` : ''}
                  </div>
                )}
              </div>
            )}
            <div className="field-hint">{t('Changes to language apply on the next recording.')}</div>
          </div>

          <div>
            <label className="field-label" htmlFor="live-hints">
              {t('Vocabulary hints')} <span style={{ fontWeight: 400, color: 'var(--muted)' }}>({t('Optional')})</span>
            </label>
            <input
              id="live-hints"
              className="input"
              value={hints}
              disabled={busy || live.status === 'starting'}
              onChange={(e) => setHints(e.target.value)}
              placeholder={t('Names, titles or topics (optional)')}
              title={t('Names, titles or topics (optional)')}
              maxLength={200}
            />
            <div className="field-hint">{t('Biases recognition towards the words you type here.')}</div>
          </div>

          <div className="switch-row" style={{ padding: '4px 0 0', borderTop: 'none' }}>
            <div>
              <div className="sw-title">{t('Second pass when I stop (better accuracy)')}</div>
              <div className="sw-desc">{t('Second pass re-reads the recording with the accurate setting. Your edits are never overwritten.')}</div>
            </div>
            <Switch label={t('Second pass when I stop (better accuracy)')} checked={settings.liveRefine} onChange={(v) => setSettings({ liveRefine: v })} />
          </div>

          <div className="callout text-[12.5px]">
            <IconInfo size={15} />
            <span>{t('Streaming uses the fast greedy setting. When you stop, the second pass re-reads the recording with beam 4 and TinyASR’s paragraph model.')}</span>
          </div>
        </aside>
      </div>

      <ConfirmDialog
        open={confirmDiscard}
        title={t('Discard recording?')}
        body={t('The recording and its partial transcript will be lost.')}
        confirmLabel={t('Discard')}
        danger
        onCancel={() => setConfirmDiscard(false)}
        onConfirm={discard}
      />
    </div>
  );
}

export function liveModelCoverage(): string[] {
  // Kept for tests / debugging: every language tinylid knows that a bundled pack covers.
  const ids = new Set<string>(BUNDLED_PREVIEW_MODELS);
  return ALL_LANGUAGES.filter((l) => [...ids].some((id) => modelById(id)?.langs.some((x) => x.code === l.code))).map((l) => l.code);
}
