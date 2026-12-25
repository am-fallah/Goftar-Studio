// Licenses page: license of Goftar Studio and attribution for bundled third-party components.

import { useT } from '../lib/i18n';
import { UPSTREAM, RUNTIME_FILES } from '../lib/models/catalog';
import { IconExternal } from '../components/Icons';

interface Component {
  name: string;
  version: string;
  license: string;
  url: string;
  note?: string;
}

const COMPONENTS: Component[] = [
  { name: 'TinyASR (runtime + models)', version: `API ${UPSTREAM.apiVersion}, commit ${UPSTREAM.commit.slice(0, 10)}`, license: 'GPL-3.0-or-later', url: UPSTREAM.repo },
  { name: 'TinyASR language models', version: `TelegramMessenger/TinyASR @ ${UPSTREAM.hfRevision.slice(0, 10)}`, license: 'GPL-3.0-or-later (upstream)', url: `https://huggingface.co/${UPSTREAM.hfRepo}` },
  { name: 'FFmpeg WASM core', version: '0.12.10', license: 'GPL-2.0-or-later', url: 'https://github.com/ffmpegwasm/ffmpeg.wasm', note: 'Used only as a local fallback for containers the browser cannot decode.' },
  { name: '@ffmpeg/ffmpeg', version: '0.12.15', license: 'MIT', url: 'https://github.com/ffmpegwasm/ffmpeg.wasm' },
  { name: 'React / React DOM', version: '19.3.1', license: 'MIT', url: 'https://react.dev' },
  { name: 'Vazirmatn', version: '5.3.1 (variable)', license: 'OFL-1.1', url: 'https://github.com/rastikerdar/vazirmatn', note: 'Bundled Persian/Arabic-script UI typeface.' },
  { name: 'Tailwind CSS', version: '4.3.5', license: 'MIT', url: 'https://tailwindcss.com', note: 'Build-time CSS utilities.' },
  { name: 'Vite', version: '8.4.6', license: 'MIT', url: 'https://vite.dev', note: 'Build tool.' },
  { name: 'Vitest', version: '5.1.2', license: 'MIT', url: 'https://vitest.dev', note: 'Test runner.' },
  { name: 'Playwright', version: '1.66.1', license: 'Apache-2.0', url: 'https://playwright.dev', note: 'End-to-end browser tests.' },
  { name: 'fake-indexeddb', version: '6.2.9', license: 'Apache-2.0', url: 'https://github.com/dumbmatter/fakeIndexedDB', note: 'Unit-test shim.' },
];

export function LicensesPage() {
  const t = useT();
  return (
    <div className="page" style={{ maxWidth: 900 }}>
      <div className="page-head">
        <div>
          <div className="eyebrow">{t('Licenses')}</div>
          <h1 className="page-title">{t('Licenses & attribution')}</h1>
          <p className="page-sub">
            {t('Goftar Studio is free software released under the GNU General Public License v3.0 or later.')}
          </p>
        </div>
      </div>

      <article className="card card-pad doc grid gap-5">
        <section>
          <h2 className="text-base font-semibold">{t('Goftar Studio')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('Copyright © 2026 Goftar Studio contributors. Licensed under GPL-3.0-or-later. You may run, study, share and modify this program; if you distribute it or a modified version, you must provide the corresponding source under the same license and keep the notices below.')}
          </p>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('Why GPL-3.0-or-later')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('Goftar Studio links against TinyASR (GPL-3.0-or-later) and bundles an FFmpeg WASM build (GPL-2.0-or-later). Distributing a combined work with these components requires a compatible license, and GPL-3.0-or-later satisfies both. The FFmpeg fallback is downloaded with the app bundle; it can be removed for a smaller build, at the cost of MKV/AVI/MPEG/TS decoding.')}
          </p>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('Speech engine & runtime')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            TinyASR — {t('Copyright the TinyASR authors (dkaraush / Telegram).')}{' '}
            <a href={UPSTREAM.repo} target="_blank" rel="noreferrer" className="underline inline-flex items-center gap-1">
              {UPSTREAM.repo.replace('https://', '')} <IconExternal size={12} />
            </a>{' '}
            · {t('Source revision')} <span className="mono">{UPSTREAM.commit}</span>.
          </p>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('The WebAssembly runtime files are unmodified upstream builds and are redistributed with the app. The model catalog and its SHA-256 checksums are derived from the upstream repository at the pinned revision. Language packs are downloaded on demand or bundled from upstream artifacts; each pack is redistributed under the upstream GPL-3.0-or-later license.')}
          </p>
          <ul className="mt-2 grid gap-1 text-xs mono" style={{ color: 'var(--muted)' }}>
            {Object.keys(RUNTIME_FILES).map((name) => (
              <li key={name}>{name}</li>
            ))}
          </ul>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('Third-party components')}</h2>
          <div className="table-wrap mt-2">
            <table className="table">
              <thead>
                <tr>
                  <th>{t('Component')}</th>
                  <th>{t('Version')}</th>
                  <th>{t('License')}</th>
                  <th>{t('Project')}</th>
                </tr>
              </thead>
              <tbody>
                {COMPONENTS.map((c) => (
                  <tr key={c.name}>
                    <td>
                      <strong>{c.name}</strong>
                      {c.note && (
                        <div className="text-xs" style={{ color: 'var(--muted)' }}>
                          {t(c.note)}
                        </div>
                      )}
                    </td>
                    <td className="text-xs">{c.version}</td>
                    <td className="text-xs">{c.license}</td>
                    <td className="text-xs">
                      <a href={c.url} target="_blank" rel="noreferrer" className="underline inline-flex items-center gap-1">
                        {c.url.replace(/^https:\/\//, '').split('/')[0]} <IconExternal size={11} />
                      </a>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('Obtaining source')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('The complete corresponding source of Goftar Studio is this release’s source archive set, shipped alongside the app on the same host: the application source, build scripts, tests, documentation, upstream metadata and package manifests, plus the pinned public build inputs (TinyASR runtime and models, FFmpeg WASM core). Upstream sources for TinyASR, FFmpeg WASM and the other components are available at the links above.')}
          </p>
          <ul className="mt-2 grid gap-1 text-sm">
            <li>
              <a href="/source/goftar-studio-2.0.0-source.tar.gz" className="underline mono text-xs">goftar-studio-2.0.0-source.tar.gz</a>
            </li>
            <li>
              <a href="/source/goftar-studio-2.0.0-runtime-models.tar.gz" className="underline mono text-xs">goftar-studio-2.0.0-runtime-models.tar.gz</a>
            </li>
            <li>
              <a href="/source/goftar-studio-2.0.0-ffmpeg.tar.gz" className="underline mono text-xs">goftar-studio-2.0.0-ffmpeg.tar.gz</a>
            </li>
            <li>
              <a href="/source/README.txt" className="underline mono text-xs">README.txt</a> ·{' '}
              <a href="/source/SHA256SUMS" className="underline mono text-xs">SHA256SUMS</a>
            </li>
          </ul>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('License texts')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('Full license texts shipped with this build:')}{' '}
            <a href="/legal/LICENSE.txt" target="_blank" rel="noreferrer" className="underline">
              LICENSE.txt
            </a>{' '}
            (GNU GPL v3.0) ·{' '}
            <a href="/legal/NOTICE.txt" target="_blank" rel="noreferrer" className="underline">
              NOTICE.txt
            </a>{' '}
            ({t('attribution')}) ·{' '}
            <a href="/legal/Vazirmatn-OFL.txt" target="_blank" rel="noreferrer" className="underline">
              Vazirmatn-OFL.txt
            </a>{' '}
            ({t('OFL-1.1')})
          </p>
        </section>

        <section>
          <h2 className="text-base font-semibold">{t('No warranty')}</h2>
          <p className="mt-2 text-sm" style={{ color: 'var(--ink-2)', lineHeight: 1.7 }}>
            {t('This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.')}
          </p>
        </section>
      </article>
    </div>
  );
}
