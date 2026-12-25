// React hooks that adapt module-level stores (batch queue, live recording, installed models, project list) to
// useSyncExternalStore, plus small browser-state hooks.

import { useEffect, useState, useSyncExternalStore } from 'react';
import { batchController, type BatchJob } from './asr/batch';
import { liveController, type LiveState } from './asr/live';
import { listInstalledModels, onModelsChanged, type ModelMeta } from './models/store';
import { listProjectSummaries, onProjectsChanged } from './projects/store';
import type { ProjectSummary } from './types';

// ---- Batch queue ------------------------------------------------------------------------------------------------

export function useBatchJobs(): BatchJob[] {
  return useSyncExternalStore(batchController.subscribe, batchController.getJobs, batchController.getJobs);
}

// ---- Live recording ---------------------------------------------------------------------------------------------

export function useLiveState(): LiveState {
  return useSyncExternalStore(liveController.subscribe, liveController.getState, liveController.getState);
}

// ---- Installed models -------------------------------------------------------------------------------------------

let installedModels: ModelMeta[] = [];
const modelSubs = new Set<() => void>();
let modelsStarted = false;

async function refreshModels(): Promise<void> {
  const next = await listInstalledModels().catch(() => [] as ModelMeta[]);
  installedModels = next.slice().sort((a, b) => a.id.localeCompare(b.id));
  for (const cb of modelSubs) cb();
}

export function refreshInstalledModels(): Promise<void> {
  return refreshModels();
}

function subscribeModels(cb: () => void): () => void {
  modelSubs.add(cb);
  if (!modelsStarted) {
    modelsStarted = true;
    onModelsChanged(() => void refreshModels());
    void refreshModels();
  }
  return () => modelSubs.delete(cb);
}

const getInstalled = (): ModelMeta[] => installedModels;

export function useInstalledModels(): ModelMeta[] {
  return useSyncExternalStore(subscribeModels, getInstalled, getInstalled);
}

// ---- Project summaries ------------------------------------------------------------------------------------------

let projectRows: ProjectSummary[] = [];
const projectSubs = new Set<() => void>();
let projectsLoaded = false;

async function loadProjects(): Promise<void> {
  const next = await listProjectSummaries().catch(() => [] as ProjectSummary[]);
  projectRows = next;
  projectsLoaded = true;
  for (const cb of projectSubs) cb();
}

export function refreshProjects(): Promise<void> {
  return loadProjects();
}

let projectsWired = false;
function subscribeProjects(cb: () => void): () => void {
  projectSubs.add(cb);
  if (!projectsWired) {
    projectsWired = true;
    onProjectsChanged(() => void loadProjects());
  }
  if (!projectsLoaded) void loadProjects();
  return () => projectSubs.delete(cb);
}

const getProjects = (): ProjectSummary[] => projectRows;

export function useProjects(): { rows: ProjectSummary[]; loaded: boolean; refresh: () => Promise<void> } {
  const rows = useSyncExternalStore(subscribeProjects, getProjects, getProjects);
  return { rows, loaded: projectsLoaded, refresh: refreshProjects };
}

// ---- Online state -----------------------------------------------------------------------------------------------

export function useOnline(): boolean {
  const [online, setOnline] = useState(() => (typeof navigator === 'undefined' ? true : navigator.onLine !== false));
  useEffect(() => {
    const up = () => setOnline(true);
    const down = () => setOnline(false);
    window.addEventListener('online', up);
    window.addEventListener('offline', down);
    return () => {
      window.removeEventListener('online', up);
      window.removeEventListener('offline', down);
    };
  }, []);
  return online;
}

// ---- Media query ------------------------------------------------------------------------------------------------

export function useMediaQuery(query: string): boolean {
  const [matches, setMatches] = useState(() => (typeof window === 'undefined' ? false : window.matchMedia(query).matches));
  useEffect(() => {
    const mq = window.matchMedia(query);
    const onChange = () => setMatches(mq.matches);
    onChange();
    mq.addEventListener('change', onChange);
    return () => mq.removeEventListener('change', onChange);
  }, [query]);
  return matches;
}

// ---- Object URL lifecycle ---------------------------------------------------------------------------------------

/** Create (and revoke) an object URL for a Blob/File. Returns null while `blob` is null. */
export function useObjectUrl(blob: Blob | null | undefined): string | null {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    if (!blob) {
      setUrl(null);
      return;
    }
    const u = URL.createObjectURL(blob);
    setUrl(u);
    return () => URL.revokeObjectURL(u);
  }, [blob]);
  return url;
}
