// Application shell: responsive sidebar / mobile drawer, hash routing, offline & update notices, toast host.

import { useEffect, useRef, useState } from 'react';
import { useRoute, type Route } from './lib/router';
import { useT } from './lib/i18n';
import { useLiveState, useBatchJobs, useOnline } from './lib/hooks';
import { useSettings } from './lib/settings';
import { UPSTREAM } from './lib/models/catalog';
import { Toasts, toast } from './components/Toasts';
import {
  IconAudio,
  IconCube,
  IconFolder,
  IconHome,
  IconLock,
  IconMenu,
  IconMic,
  IconSettings,
  IconX,
  Logo,
} from './components/Icons';
import { HomePage } from './pages/Home';
import { LivePage } from './pages/Live';
import { AudioVideoPage } from './pages/AudioVideo';
import { ProjectsPage } from './pages/Projects';
import { StudioPage } from './pages/Studio';
import { ModelsPage } from './pages/Models';
import { SettingsPage } from './pages/Settings';
import { PrivacyPage } from './pages/Privacy';
import { LicensesPage } from './pages/Licenses';

const APP_VERSION = '2.0.0';

type NavKey = 'home' | 'live' | 'audio' | 'projects' | 'models' | 'settings';

function activeNav(route: Route): NavKey | null {
  switch (route.name) {
    case 'home':
      return 'home';
    case 'live':
      return 'live';
    case 'audio':
      return 'audio';
    case 'project':
    case 'projects':
      return 'projects';
    case 'models':
      return 'models';
    case 'settings':
      return 'settings';
    default:
      return null;
  }
}

export function App() {
  const route = useRoute();
  const t = useT();
  const settings = useSettings();
  const live = useLiveState();
  const jobs = useBatchJobs();
  const online = useOnline();
  const [menuOpen, setMenuOpen] = useState(false);
  const mainRef = useRef<HTMLElement>(null);

  const menuBtnRef = useRef<HTMLButtonElement>(null);

  // Close the mobile drawer whenever the route changes.
  useEffect(() => {
    setMenuOpen(false);
  }, [route.name, route.name === 'project' ? route.id : '', route.name === 'settings' ? route.section : '']);

  // Escape closes the mobile drawer and returns focus to the menu button.
  useEffect(() => {
    if (!menuOpen) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      setMenuOpen(false);
      menuBtnRef.current?.focus();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [menuOpen]);

  // Offline / online toasts (only after the first render so the initial state does not toast).
  const wasOnline = useRef(online);
  useEffect(() => {
    if (wasOnline.current === online) return;
    wasOnline.current = online;
    if (!online) toast(t('Offline — using cached app and installed packs'), 'warn');
    else toast(t('Back online'), 'info');
  }, [online, t]);

  // Update the document title per route.
  useEffect(() => {
    const names: Record<string, string> = {
      home: '',
      live: t('Live'),
      audio: t('Audio & Video'),
      projects: t('Projects'),
      project: t('Transcript'),
      models: t('Models'),
      settings: t('Settings'),
      privacy: t('Privacy'),
      licenses: t('Licenses'),
    };
    const part = names[route.name] ?? '';
    document.title = part ? `${part} — Goftar Studio` : 'Goftar Studio — Local Speech to Text';
  }, [route, t]);

  const active = activeNav(route);
  const liveBusy = live.status === 'starting' || live.status === 'listening' || live.status === 'paused' || live.status === 'stopping' || live.status === 'refining';
  const activeJobs = jobs.filter((j) => j.status === 'queued' || j.status === 'running').length;

  const nav: Array<{ key: NavKey; href: string; label: string; icon: React.ReactNode; badge?: string }> = [
    { key: 'home', href: '#/', label: t('Home'), icon: <IconHome size={17} /> },
    { key: 'live', href: '#/live', label: t('Live'), icon: <IconMic size={17} />, badge: liveBusy ? '●' : undefined },
    { key: 'audio', href: '#/audio', label: t('Audio & Video'), icon: <IconAudio size={17} />, badge: activeJobs ? String(activeJobs) : undefined },
    { key: 'projects', href: '#/projects', label: t('Projects'), icon: <IconFolder size={17} /> },
    { key: 'models', href: '#/models', label: t('Models'), icon: <IconCube size={17} /> },
    { key: 'settings', href: '#/settings', label: t('Settings'), icon: <IconSettings size={17} /> },
  ];

  let page: React.ReactNode;
  switch (route.name) {
    case 'live':
      page = <LivePage />;
      break;
    case 'audio':
      page = <AudioVideoPage />;
      break;
    case 'projects':
      page = <ProjectsPage />;
      break;
    case 'project':
      page = <StudioPage projectId={route.id} />;
      break;
    case 'models':
      page = <ModelsPage />;
      break;
    case 'settings':
      page = <SettingsPage section={route.section} />;
      break;
    case 'privacy':
      page = <PrivacyPage />;
      break;
    case 'licenses':
      page = <LicensesPage />;
      break;
    case 'home':
    default:
      page = <HomePage />;
  }

  return (
    <div className="app-shell" dir={settings.uiLang === 'fa' ? 'rtl' : 'ltr'}>
      <button
        type="button"
        className="skip-link"
        onClick={() => {
          mainRef.current?.focus();
          mainRef.current?.scrollIntoView();
        }}
      >
        {t('Skip to content')}
      </button>

      {menuOpen && <div className="drawer-backdrop" onClick={() => setMenuOpen(false)} aria-hidden="true" />}
      <aside className={`sidebar${menuOpen ? ' open' : ''}`} aria-label={t('Home')}>
        <div className="brand">
          <Logo size={32} />
          <div style={{ minWidth: 0, flex: 1 }}>
            <div className="brand-name">Goftar Studio</div>
            <div className="brand-sub">{settings.uiLang === 'fa' ? 'گفتار · گفتار به متن محلی' : 'Local speech to text'}</div>
          </div>
          <span className="brand-edition" aria-hidden="true">2.0</span>
          <button type="button" className="btn btn-ghost btn-icon btn-sm drawer-close" aria-label={t('Close menu')} onClick={() => setMenuOpen(false)}>
            <IconX size={16} />
          </button>
        </div>

        <nav className="nav-stack" aria-label="Main">
          <div className="nav-label">{t('Workspace')}</div>
          <div className="nav-list">
            {nav.slice(0, 4).map((item) => (
              <a
                key={item.key}
                href={item.href}
                className="nav-item"
                aria-current={active === item.key ? 'page' : undefined}
                onClick={() => setMenuOpen(false)}
              >
                {item.icon}
                <span>{item.label}</span>
                {item.badge && (
                  <span className={`nav-badge${item.badge === '●' ? ' nav-badge-live' : ''}`} aria-label={item.key === 'live' ? t('Live') : undefined}>
                    {item.badge}
                  </span>
                )}
              </a>
            ))}
          </div>
          <div className="nav-label nav-label-spaced">{t('System')}</div>
          <div className="nav-list">
            {nav.slice(4).map((item) => (
              <a
                key={item.key}
                href={item.href}
                className="nav-item"
                aria-current={active === item.key ? 'page' : undefined}
                onClick={() => setMenuOpen(false)}
              >
                {item.icon}
                <span>{item.label}</span>
              </a>
            ))}
          </div>
        </nav>

        <div className="sidebar-foot">
          <div className="privacy-pill">
            <span className="privacy-pill-icon">
              <IconLock size={14} />
            </span>
            <div>
              <strong>{t('100% on-device')}</strong>
              {t('Nothing leaves this browser.')}{' '}
              <a href="#/privacy" onClick={() => setMenuOpen(false)}>
                {t('Privacy')}
              </a>
            </div>
          </div>
          <div className="sidebar-meta">
            <span>
              {t('Version')} {APP_VERSION} · GPL-3.0
            </span>
            <a href="#/licenses" onClick={() => setMenuOpen(false)}>
              {t('Licenses')}
            </a>
          </div>
        </div>
      </aside>

      <div className="main-col">
        <header className="mobile-topbar">
          <button ref={menuBtnRef} type="button" className="btn btn-ghost btn-icon" aria-label={t('Open menu')} aria-expanded={menuOpen} onClick={() => setMenuOpen(true)}>
            <IconMenu size={19} />
          </button>
          <Logo size={26} />
          <span className="mobile-topbar-title">Goftar Studio</span>
          <span className={`badge mobile-topbar-badge ${online ? 'badge-good' : 'badge-warn'}`}>
            <span className="dot" />
            {online ? t('100% on-device') : t('Offline')}
          </span>
        </header>

        <main id="main" ref={mainRef} tabIndex={-1} style={{ outline: 'none', flex: 1 }}>
          {page}
        </main>
      </div>

      <Toasts />
      <span className="sr-only" data-app-version={APP_VERSION} data-upstream-commit={UPSTREAM.commit} />
    </div>
  );
}
