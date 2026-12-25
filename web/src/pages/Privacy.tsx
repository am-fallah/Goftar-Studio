// Privacy page: what Goftar Studio does (and does not) do with your data.

import { useT } from '../lib/i18n';
import { UPSTREAM } from '../lib/models/catalog';
import { IconCheck, IconLock, IconShield, IconX } from '../components/Icons';

export function PrivacyPage() {
  const t = useT();
  return (
    <div className="page" style={{ maxWidth: 820 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Privacy')}</div>
          <h1 className="page-title">{t('What happens to your data')}</h1>
          <p className="page-sub">
            {t('Goftar Studio is a static web app. There is no Goftar server, no account system, no analytics and no telemetry.')}
          </p>
        </div>
      </div>

      <article className="card card-pad doc grid gap-5">
        <section>
          <h2 className="flex items-center gap-2 text-base font-semibold">
            <IconLock size={17} /> {t('What stays on your device')}
          </h2>
          <ul className="mt-2 grid gap-1.5 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            <li>• {t('Microphone audio, dropped audio and video files, and the PCM produced by decoding them.')}</li>
            <li>• {t('Transcripts, subtitle cues, speaker labels, edits and project metadata (IndexedDB).')}</li>
            <li>• {t('Installed TinyASR language packs and the TinyLID detector, verified by checksum (IndexedDB).')}</li>
            <li>• {t('Source media saved for playback, when enabled, in the browser’s private file system (OPFS).')}</li>
            <li>• {t('Settings, including your theme and interface language, and the time of the last model update check (localStorage).')}</li>
          </ul>
        </section>

        <section>
          <h2 className="flex items-center gap-2 text-base font-semibold">
            <IconX size={17} /> {t('What is never sent')}
          </h2>
          <ul className="mt-2 grid gap-1.5 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            <li>• {t('Audio, video, transcripts and project names. Inference runs in WebAssembly inside this tab.')}</li>
            <li>• {t('No cookies, no fingerprinting, no advertising identifiers and no third-party scripts.')}</li>
            <li>• {t('No Web Speech API or remote speech service is used as a substitute.')}</li>
          </ul>
        </section>

        <section>
          <h2 className="flex items-center gap-2 text-base font-semibold">
            <IconShield size={17} /> {t('Network requests that can happen')}
          </h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('After the app is loaded, it only uses the network when you ask it to:')}
          </p>
          <ul className="mt-2 grid gap-1.5 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            <li>
              • {t('Downloading a language pack you explicitly install on the Models page, from the bundled copy, your custom mirror, Hugging Face or GitHub. The request contains only the model file name. Every download is verified against the pinned SHA-256 checksum before it is stored or used.')}
            </li>
            <li>
              • {t('Checking for language pack updates from the Models page. This contacts Hugging Face for the repository revision and file list, then downloads the packs you choose to update. Audio, transcripts and project data are never included, and the check never runs on its own.')}
            </li>
            <li>
              • {t('Downloading a new version of the app itself when you reload while online.')}
            </li>
          </ul>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('Once the app shell and the packs you need are cached, the app works with the network completely disabled.')}{' '}
            <a href="#/settings?s=storage" className="underline">
              {t('Model sources can be restricted to offline/local only in Models.')}
            </a>
          </p>
        </section>

        <section>
          <h2 className="flex items-center gap-2 text-base font-semibold">
            <IconCheck size={17} /> {t('Your controls')}
          </h2>
          <ul className="mt-2 grid gap-1.5 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            <li>• {t('Delete any project, clear stored media, remove installed models or clear all local data from Settings → Storage & data.')}</li>
            <li>• {t('Export projects as JSON, transcripts as TXT/Markdown/JSON/CSV and subtitles as SRT/WebVTT/SBV at any time.')}</li>
            <li>• {t('Stored media and projects are subject to browser eviction unless persistent storage is granted.')}</li>
          </ul>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('Third parties')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('The speech engine is TinyASR by dkaraush (Telegram), compiled to WebAssembly and pinned to commit')}{' '}
            <span className="mono">{UPSTREAM.commit.slice(0, 12)}</span>. {t('Models are published in the Hugging Face repository')}{' '}
            <span className="mono">{UPSTREAM.hfRepo}</span>. {t('Those hosts see a request for a file or the repository metadata only when you download a pack or check for updates, as with any download.')}
          </p>
        </section>
      </article>
    </div>
  );
}
