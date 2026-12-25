// Export dialog: format picker (TXT, MD, JSON, CSV, SRT, VTT, SBV), options, live preview and download.

import { useEffect, useMemo, useState } from 'react';
import { useT } from '../lib/i18n';
import { setSettings } from '../lib/settings';
import { DEFAULT_EXPORT_OPTIONS, type ExportFormat, type ExportOptions, type Project } from '../lib/types';
import { buildExport, defaultBaseName } from '../lib/export/exporters';
import { downloadBlob } from '../lib/util';
import { toast } from './Toasts';
import { Button, Field, Modal, Segmented, Switch } from './ui';
import { IconDownload } from './Icons';

const FORMATS: Array<{ value: ExportFormat; label: string; hint: string; ext: string; group: 'text' | 'subs' }> = [
  { value: 'txt', label: 'TXT', hint: 'Text file', ext: '.txt', group: 'text' },
  { value: 'md', label: 'Markdown', hint: 'Markdown document', ext: '.md', group: 'text' },
  { value: 'json', label: 'JSON', hint: 'Structured JSON', ext: '.json', group: 'text' },
  { value: 'csv', label: 'CSV', hint: 'Spreadsheet CSV', ext: '.csv', group: 'text' },
  { value: 'srt', label: 'SRT', hint: 'Subtitles — SubRip', ext: '.srt', group: 'subs' },
  { value: 'vtt', label: 'WebVTT', hint: 'Subtitles — WebVTT', ext: '.vtt', group: 'subs' },
  { value: 'sbv', label: 'SBV', hint: 'Subtitles — YouTube SBV', ext: '.sbv', group: 'subs' },
];

const isSubtitle = (f: ExportFormat): boolean => f === 'srt' || f === 'vtt' || f === 'sbv';

export function ExportDialog({
  project,
  open,
  onClose,
  initialFormat,
  onlySubtitles,
  variant = 'edited',
}: {
  project: Project;
  open: boolean;
  onClose: () => void;
  initialFormat?: ExportFormat;
  onlySubtitles?: boolean;
  variant?: 'edited' | 'original';
}) {
  const t = useT();
  const [opts, setOpts] = useState<ExportOptions>(() => ({
    ...DEFAULT_EXPORT_OPTIONS,
    format: initialFormat ?? (onlySubtitles ? 'srt' : 'txt'),
    baseName: defaultBaseName(project),
    variant,
  }));

  // Re-initialise each time the dialog opens.
  useEffect(() => {
    if (!open) return;
    setOpts({
      ...DEFAULT_EXPORT_OPTIONS,
      format: initialFormat ?? (onlySubtitles ? 'srt' : 'txt'),
      baseName: defaultBaseName(project),
      variant,
    });
  }, [open, initialFormat, onlySubtitles, project, variant]);

  const patch = (p: Partial<ExportOptions>) => setOpts((o) => ({ ...o, ...p }));

  const result = useMemo(() => {
    if (!open) return null;
    try {
      return buildExport(project, opts);
    } catch (err) {
      return { error: err instanceof Error ? err.message : String(err), fileName: '', mime: '', text: '', blob: new Blob() };
    }
  }, [open, project, opts]);

  const sub = isSubtitle(opts.format);
  const noTimestamps = sub || opts.format === 'json';
  const formats = onlySubtitles ? FORMATS.filter((f) => f.group === 'subs') : FORMATS;
  const preview = result ? ('error' in result && result.error ? result.error : result.text.slice(0, 2600)) : '';

  const hasCustomCues = Boolean(project.cues && project.cues.length);
  const editedCueCount = project.segments.filter((s) => s.edited).length;

  return (
    <Modal
      open={open}
      onClose={onClose}
      title={t('Export options')}
      size="lg"
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t('Close')}
          </Button>
          <Button
            variant="primary"
            disabled={!result || 'error' in result}
            onClick={() => {
              if (!result || 'error' in result) return;
              downloadBlob(result.blob, result.fileName);
              if (isSubtitle(opts.format)) setSettings({ lastExportFormat: opts.format });
              toast(t('Transcript exported'), 'success');
              onClose();
            }}
          >
            <IconDownload size={15} />
            {t('Download {ext}', { ext: FORMATS.find((f) => f.value === opts.format)?.ext ?? '' })}
          </Button>
        </>
      }
    >
      <div className="grid gap-4">
        <div>
          <div className="field-label">{t('Format')}</div>
          <div className="flex flex-wrap gap-2" role="radiogroup" aria-label={t('Format')}>
            {formats.map((f) => (
              <button
                key={f.value}
                type="button"
                role="radio"
                aria-checked={opts.format === f.value}
                title={t(f.hint)}
                onClick={() => patch({ format: f.value })}
                className="btn btn-sm"
                style={
                  opts.format === f.value
                    ? { background: 'var(--accent)', color: 'var(--accent-ink)', borderColor: 'transparent' }
                    : { background: 'var(--surface)', borderColor: 'var(--line-strong)' }
                }
              >
                {f.label}
              </button>
            ))}
          </div>
        </div>

        {!sub && (
          <div>
            <div className="field-label">{t('Content')}</div>
            <Segmented
              ariaLabel={t('Content')}
              value={opts.variant}
              onChange={(v) => patch({ variant: v })}
              options={[
                { value: 'edited', label: t('Current transcript (with my edits)') },
                { value: 'original', label: t('Original ASR output (before edits)') },
              ]}
            />
            {opts.variant === 'original' && (editedCueCount > 0 || project.refined) && (
              <div className="field-hint">{t('Original variant uses the untouched ASR text; custom subtitle edits only apply to the edited variant.')}</div>
            )}
          </div>
        )}

        <div className="grid grid-cols-1 gap-x-6 sm:grid-cols-2">
          <div className="switch-row">
            <div>
              <div className="sw-title">{t('Include timestamps')}</div>
              {(noTimestamps || opts.format === 'srt' || opts.format === 'vtt' || opts.format === 'sbv') && opts.format !== 'txt' && opts.format !== 'md' && opts.format !== 'csv' ? (
                <div className="sw-desc">{t('Subtitles are generated from segments with exact word timings.')}</div>
              ) : null}
            </div>
            <Switch label={t('Include timestamps')} checked={sub || opts.format === 'json' ? true : opts.timestamps} disabled={noTimestamps} onChange={(v) => patch({ timestamps: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Include speakers')}</div>
            <Switch label={t('Include speakers')} checked={opts.speakers} disabled={sub} onChange={(v) => patch({ speakers: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Use edited cues from the Subtitle editor')}</div>
            <Switch label={t('Use edited cues from the Subtitle editor')} checked={opts.useEditedCues} disabled={!sub || opts.variant === 'original' || !hasCustomCues} onChange={(v) => patch({ useEditedCues: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Apply global subtitle offset')}</div>
            <Switch label={t('Apply global subtitle offset')} checked={opts.applyOffset} disabled={project.offset === 0} onChange={(v) => patch({ applyOffset: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Include word timings (JSON)')}</div>
            <Switch label={t('Include word timings (JSON)')} checked={opts.includeWords} disabled={opts.format !== 'json'} onChange={(v) => patch({ includeWords: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Normalize Arabic Yeh/Kaf (ي→ی، ك→ک)')}</div>
            <Switch label="Normalize" checked={opts.normalizePersian} onChange={(v) => patch({ normalizePersian: v })} />
          </div>
          <div className="switch-row">
            <div className="sw-title">{t('Persian digits')}</div>
            <Switch label={t('Persian digits')} checked={opts.persianDigits} onChange={(v) => patch({ persianDigits: v })} />
          </div>
        </div>

        <Field label={t('File name')} htmlFor="export-basename">
          <div className="flex items-center gap-2">
            <input id="export-basename" className="input" value={opts.baseName} onChange={(e) => patch({ baseName: e.target.value })} />
            <span className="badge">{FORMATS.find((f) => f.value === opts.format)?.ext}</span>
          </div>
        </Field>

        <div>
          <div className="flex items-center justify-between mb-1.5">
            <span className="field-label" style={{ marginBottom: 0 }}>
              {t('Preview')}
            </span>
            <span className="text-xs" style={{ color: 'var(--muted)' }}>
              {t('The full file is downloaded — this is a short preview.')}
            </span>
          </div>
          <pre
            className="logbox"
            dir="auto"
            style={{ maxHeight: 210, margin: 0, whiteSpace: opts.format === 'json' || opts.format === 'md' ? 'pre-wrap' : 'pre-wrap' }}
          >
            {preview || t('Preview is empty.')}
          </pre>
        </div>
      </div>
    </Modal>
  );
}
