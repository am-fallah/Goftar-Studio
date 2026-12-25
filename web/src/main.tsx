import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import '@fontsource-variable/vazirmatn';
import './styles.css';
import { initSettings, getSettings } from './lib/settings';
import { App } from './App';
import { toast } from './components/Toasts';
import { addLog } from './lib/diagnostics';
import { translate } from './lib/i18n';

initSettings();

const rootEl = document.getElementById('root');
if (!rootEl) throw new Error('Root element #root is missing');
createRoot(rootEl).render(
  <StrictMode>
    <App />
  </StrictMode>,
);

// ---- Service worker: offline app shell + updates -----------------------------------------------------------------
if ('serviceWorker' in navigator && import.meta.env.PROD) {
  const register = async () => {
    try {
      const reg = await navigator.serviceWorker.register('/sw.js', { scope: '/' });
      addLog('sw', 'info', `registered (scope ${reg.scope})`);
      const t = (k: string) => translate(getSettings().uiLang, k);
      const offerUpdate = (worker: ServiceWorker | null) => {
        if (!worker) return;
        toast(t('Update ready — reload to use the new version'), 'info', {
          actionLabel: t('Reload'),
          timeout: 0,
          onAction: () => {
            worker.postMessage({ type: 'SKIP_WAITING' });
            setTimeout(() => location.reload(), 150);
          },
        });
      };
      if (reg.waiting) offerUpdate(reg.waiting);
      reg.addEventListener('updatefound', () => {
        const nw = reg.installing;
        if (!nw) return;
        nw.addEventListener('statechange', () => {
          if (nw.state === 'installed' && navigator.serviceWorker.controller) offerUpdate(nw);
        });
      });
      navigator.serviceWorker.addEventListener('message', (ev: MessageEvent) => {
        const data = ev.data as { type?: string; cached?: number; failed?: number } | null;
        if (data?.type === 'precache-done') {
          addLog('sw', data.failed ? 'warn' : 'info', `precache complete: ${data.cached} cached, ${data.failed} failed`);
          toast(t('App is ready to work offline.'), 'success');
        }
      });
      if (!navigator.serviceWorker.controller) {
        toast(t('Installing app for offline use…'), 'info', { timeout: 2500 });
      }
      // Periodically check for a new version when the tab regains focus.
      document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'visible') void reg.update().catch(() => undefined);
      });
    } catch (err) {
      addLog('sw', 'warn', `registration failed: ${err instanceof Error ? err.message : String(err)}`);
    }
  };
  window.addEventListener('load', () => void register(), { once: true });
}
