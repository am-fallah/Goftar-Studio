// Toast notifications: a small external store + the rendering component.

import { useSyncExternalStore } from 'react';
import { uid } from '../lib/util';

export type ToastKind = 'info' | 'success' | 'error' | 'warn';

export interface ToastItem {
  id: string;
  kind: ToastKind;
  message: string;
  actionLabel?: string;
  onAction?: () => void;
  /** 0 = stays until dismissed */
  timeout: number;
}

let items: ToastItem[] = [];
const subs = new Set<() => void>();

function emit(): void {
  items = items.slice();
  for (const cb of subs) cb();
}

export function toast(message: string, kind: ToastKind = 'info', opts: { actionLabel?: string; onAction?: () => void; timeout?: number } = {}): string {
  const id = uid('toast');
  const item: ToastItem = {
    id,
    kind,
    message,
    actionLabel: opts.actionLabel,
    onAction: opts.onAction,
    timeout: opts.timeout ?? (kind === 'error' ? 9000 : opts.actionLabel ? 10000 : 4500),
  };
  items = [...items, item];
  emit();
  if (item.timeout > 0) {
    setTimeout(() => dismissToast(id), item.timeout);
  }
  return id;
}

export function dismissToast(id: string): void {
  const next = items.filter((t) => t.id !== id);
  if (next.length !== items.length) {
    items = next;
    emit();
  }
}

function subscribe(cb: () => void): () => void {
  subs.add(cb);
  return () => subs.delete(cb);
}

function snapshot(): ToastItem[] {
  return items;
}

export function Toasts() {
  const list = useSyncExternalStore(subscribe, snapshot, snapshot);
  return (
    <div className="toasts" aria-live="polite" aria-atomic="false">
      {list.map((t) => (
        <div key={t.id} className={`toast toast-${t.kind}`} role={t.kind === 'error' ? 'alert' : 'status'}>
          <span className="toast-dot" aria-hidden="true" />
          <span className="toast-msg">{t.message}</span>
          {t.actionLabel && t.onAction && (
            <button
              type="button"
              className="toast-action"
              onClick={() => {
                t.onAction?.();
                dismissToast(t.id);
              }}
            >
              {t.actionLabel}
            </button>
          )}
          <button type="button" className="toast-close" aria-label="Dismiss" onClick={() => dismissToast(t.id)}>
            ×
          </button>
        </div>
      ))}
    </div>
  );
}
