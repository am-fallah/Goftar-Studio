// Tiny hash router (works from any static host, including file hashes for project ids).

import { useEffect, useState } from 'react';

export type Route =
  | { name: 'home' }
  | { name: 'live' }
  | { name: 'audio' }
  | { name: 'project'; id: string }
  | { name: 'projects' }
  | { name: 'models' }
  | { name: 'settings'; section?: string }
  | { name: 'privacy' }
  | { name: 'licenses' };

export function parseHash(hash: string): Route {
  const clean = hash.replace(/^#\/?/, '').replace(/\/+$/, '');
  const [path, query] = clean.split('?');
  const parts = path.split('/').filter(Boolean);
  const section = query ? new URLSearchParams(query).get('s') ?? undefined : undefined;
  switch (parts[0]) {
    case '':
      return { name: 'home' };
    case 'live':
      return { name: 'live' };
    case 'audio':
    case 'studio':
      return { name: 'audio' };
    case 'project':
      return parts[1] ? { name: 'project', id: decodeURIComponent(parts[1]) } : { name: 'projects' };
    case 'projects':
      return { name: 'projects' };
    case 'models':
      return { name: 'models' };
    case 'settings':
      return { name: 'settings', section };
    case 'privacy':
      return { name: 'privacy' };
    case 'licenses':
      return { name: 'licenses' };
    default:
      return { name: 'home' };
  }
}

export function navigate(path: string, opts: { replace?: boolean } = {}): void {
  const target = path.startsWith('#') ? path : `#/${path.replace(/^\/+/, '')}`;
  if (location.hash === target) return;
  if (opts.replace) {
    history.replaceState(null, '', target);
    window.dispatchEvent(new HashChangeEvent('hashchange'));
  } else {
    location.hash = target;
  }
}

export function projectPath(id: string): string {
  return `#/project/${encodeURIComponent(id)}`;
}

export function useRoute(): Route {
  const [route, setRoute] = useState<Route>(() => parseHash(location.hash));
  useEffect(() => {
    const onChange = () => {
      setRoute(parseHash(location.hash));
      // New route: make sure the page starts at the top unless a hash targeted an element.
      if (!location.hash.includes('?s=')) window.scrollTo({ top: 0 });
    };
    window.addEventListener('hashchange', onChange);
    return () => window.removeEventListener('hashchange', onChange);
  }, []);
  return route;
}
