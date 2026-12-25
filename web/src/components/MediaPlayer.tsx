// Media playback panel: plays the project's stored source media (OPFS blob URL or a freshly attached file) with
// scrubbing, speed control, segment markers and a subtitle overlay for video. When no media is stored the panel
// still lets the user attach a file for playback.

import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { Project } from '../lib/types';
import { detectTextDirection } from '../lib/text/persian';
import { formatClock } from '../lib/util';
import { useT } from '../lib/i18n';
import { IconAlert, IconAudio, IconFilm, IconHeadphones, IconPause, IconPlay, IconUpload } from './Icons';
import { Button } from './ui';

export interface PlayerSeek {
  time: number;
  nonce: number;
  play?: boolean;
}

export interface MediaPlayerProps {
  project: Project;
  mediaUrl: string | null;
  mediaLoading?: boolean;
  onAttach: (file: File) => void;
  attaching?: boolean;
  mediaError?: string | null;
  seek: PlayerSeek | null;
  onTime?: (t: number) => void;
  overlayText?: string;
  markers?: number[];
  rtl?: boolean;
}

const SPEEDS = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2];

export function MediaPlayer({ project, mediaUrl, mediaLoading, onAttach, attaching, mediaError, seek, onTime, overlayText, markers, rtl }: MediaPlayerProps) {
  const t = useT();
  const mediaRef = useRef<HTMLVideoElement | HTMLAudioElement | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const [playing, setPlaying] = useState(false);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(project.source.duration || 0);
  const [rate, setRate] = useState(1);
  const [failed, setFailed] = useState(false);
  const [dragging, setDragging] = useState(false);
  const durationRef = useRef(duration);
  durationRef.current = duration;
  const isVideo = project.source.kind === 'video';

  // Reset transport state whenever the media source changes.
  useEffect(() => {
    setPlaying(false);
    setTime(0);
    setFailed(false);
    setDuration(project.source.duration || 0);
  }, [mediaUrl, project.id, project.source.duration]);

  // Periodic time updates from the element are complemented by a rAF loop while playing.
  useEffect(() => {
    const el = mediaRef.current;
    if (!el) return;
    const onTimeUpdate = () => {
      if (!dragging) setTime(el.currentTime);
    };
    const onMeta = () => {
      if (Number.isFinite(el.duration) && el.duration > 0) setDuration(el.duration);
    };
    const onEnded = () => setPlaying(false);
    const onError = () => {
      setFailed(true);
      setPlaying(false);
    };
    const onPlay = () => setPlaying(true);
    const onPause = () => setPlaying(false);
    el.addEventListener('timeupdate', onTimeUpdate);
    el.addEventListener('loadedmetadata', onMeta);
    el.addEventListener('durationchange', onMeta);
    el.addEventListener('ended', onEnded);
    el.addEventListener('error', onError);
    el.addEventListener('play', onPlay);
    el.addEventListener('pause', onPause);
    return () => {
      el.removeEventListener('timeupdate', onTimeUpdate);
      el.removeEventListener('loadedmetadata', onMeta);
      el.removeEventListener('durationchange', onMeta);
      el.removeEventListener('ended', onEnded);
      el.removeEventListener('error', onError);
      el.removeEventListener('play', onPlay);
      el.removeEventListener('pause', onPause);
    };
  }, [mediaUrl, dragging]);

  useEffect(() => {
    if (!playing) return;
    let raf = 0;
    const tick = () => {
      const el = mediaRef.current;
      if (el) {
        if (!dragging) setTime(el.currentTime);
        raf = requestAnimationFrame(tick);
      }
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [playing, dragging]);

  useEffect(() => {
    onTime?.(time);
  }, [time, onTime]);

  // External seek requests (clicking a timestamp in the transcript or a cue).
  const lastNonce = useRef(0);
  useEffect(() => {
    if (!seek || seek.nonce === lastNonce.current) return;
    lastNonce.current = seek.nonce;
    const el = mediaRef.current;
    setTime(seek.time);
    onTime?.(seek.time);
    if (el) {
      try {
        el.currentTime = Math.max(0, seek.time);
      } catch {
        /* not seekable yet */
      }
      if (seek.play) void el.play().catch(() => undefined);
    }
  }, [seek, onTime]);

  useEffect(() => {
    const el = mediaRef.current;
    if (el) el.playbackRate = rate;
  }, [rate, mediaUrl]);

  const togglePlay = useCallback(() => {
    const el = mediaRef.current;
    if (!el) return;
    if (el.paused) void el.play().catch(() => setFailed(true));
    else el.pause();
  }, []);

  const seekBy = useCallback(
    (delta: number) => {
      const el = mediaRef.current;
      if (!el) return;
      const d = durationRef.current || el.duration || 0;
      const next = Math.max(0, Math.min(d || Infinity, el.currentTime + delta));
      try {
        el.currentTime = next;
      } catch {
        /* ignore */
      }
      setTime(next);
    },
    [],
  );

  // Keyboard shortcut: space toggles playback when the player (not a text field) has focus.
  const onKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === ' ' || e.key === 'k') {
      if ((e.target as HTMLElement).closest('input, textarea, select, button, [contenteditable="true"]')) return;
      e.preventDefault();
      togglePlay();
    } else if (e.key === 'ArrowLeft') {
      if ((e.target as HTMLElement).closest('input, textarea, select')) return;
      seekBy(rtl ? 5 : -5);
    } else if (e.key === 'ArrowRight') {
      if ((e.target as HTMLElement).closest('input, textarea, select')) return;
      seekBy(rtl ? -5 : 5);
    }
  };

  const scrubRef = useRef<HTMLDivElement>(null);
  const fracFromEvent = (clientX: number): number => {
    const el = scrubRef.current;
    if (!el) return 0;
    const rect = el.getBoundingClientRect();
    const raw = (clientX - rect.left) / Math.max(1, rect.width);
    return Math.max(0, Math.min(1, rtl ? 1 - raw : raw));
  };
  const applyScrub = (clientX: number) => {
    const f = fracFromEvent(clientX);
    const d = durationRef.current || 0;
    setTime(f * d);
  };
  const commitScrub = (clientX: number) => {
    const f = fracFromEvent(clientX);
    const d = durationRef.current || 0;
    const target = f * d;
    setTime(target);
    const el = mediaRef.current;
    if (el && d > 0) {
      try {
        el.currentTime = Math.min(d, target);
      } catch {
        /* ignore */
      }
    }
  };

  const dur = duration || project.source.duration || 0;
  const pct = dur > 0 ? Math.max(0, Math.min(1, time / dur)) : 0;
  const overlayDir = overlayText ? detectTextDirection(overlayText) : 'ltr';

  const markerEls = useMemo(() => {
    if (!markers || dur <= 0) return null;
    return markers
      .filter((m) => m > 0 && m < dur)
      .slice(0, 400)
      .map((m, i) => <span key={i} className="seg-marker" style={{ insetInlineStart: `${(m / dur) * 100}%` }} />);
  }, [markers, dur]);

  const showAttach = !mediaUrl && !mediaLoading;

  return (
    <div className="card player-card" onKeyDown={onKeyDown} tabIndex={-1} aria-label={t('Player')}>
      <div className="player-media">
        {mediaUrl && isVideo && !failed ? (
          <>
            <video ref={(el) => void (mediaRef.current = el)} src={mediaUrl} playsInline preload="metadata" onLoadedMetadata={() => setFailed(false)} />
            {overlayText && (
              <div
                dir={overlayDir}
                style={{
                  position: 'absolute',
                  insetInline: '6%',
                  bottom: 10,
                  textAlign: 'center',
                  pointerEvents: 'none',
                }}
              >
                <span
                  style={{
                    display: 'inline-block',
                    background: 'rgba(0,0,0,0.72)',
                    color: '#fff',
                    padding: '4px 10px',
                    borderRadius: 8,
                    fontSize: 14,
                    lineHeight: 1.6,
                    whiteSpace: 'pre-line',
                    maxWidth: '100%',
                  }}
                >
                  {overlayText}
                </span>
              </div>
            )}
          </>
        ) : mediaUrl && isVideo && failed ? (
          <div style={{ padding: '18px 16px', width: '100%' }}>
            <div className="callout callout-warn" style={{ background: 'rgba(255,255,255,0.08)', borderColor: 'rgba(255,255,255,0.16)', color: '#f4e3c8' }}>
              <IconAlert size={16} />
              <span>{t('The browser could not play this file’s container. Transcript playback controls still work.')}</span>
            </div>
          </div>
        ) : (
          <div className="player-audio-art">
            <div className="art-icon">{project.source.kind === 'recording' ? <IconHeadphones size={22} /> : <IconAudio size={22} />}</div>
            <div style={{ minWidth: 0 }}>
              <div style={{ fontWeight: 650, fontSize: 14, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{project.source.name}</div>
              <div style={{ fontSize: 12, opacity: 0.72, display: 'flex', alignItems: 'center', gap: 5 }}>
                {isVideo ? <IconFilm size={13} /> : <IconAudio size={13} />}
                <span>
                  {project.source.container || project.source.kind} · {formatClock(dur)}
                </span>
              </div>
            </div>
          </div>
        )}
        {mediaUrl && !isVideo && !failed && (
          <audio
            ref={(el) => void (mediaRef.current = el)}
            src={mediaUrl}
            preload="metadata"
            onLoadedMetadata={() => setFailed(false)}
            style={{ display: 'none' }}
          />
        )}
      </div>

      <div className="player-body">
        {showAttach && (
          <div className="callout" style={{ flexDirection: 'column', alignItems: 'flex-start', gap: 8 }}>
            <span style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
              <IconInfoish />
              <span>{mediaError ? mediaError : t('Original media is not stored for this project.')}</span>
            </span>
            <input
              ref={inputRef}
              type="file"
              accept={isVideo ? 'video/*,audio/*' : 'audio/*,video/*'}
              className="sr-only"
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) onAttach(f);
                e.target.value = '';
              }}
            />
            <Button size="sm" onClick={() => inputRef.current?.click()} loading={attaching}>
              <IconUpload size={14} />
              {t('Attach media file')}
            </Button>
          </div>
        )}
        {mediaLoading && <div className="skeleton" style={{ height: 34 }} />}
        {mediaUrl && failed && !isVideo && (
          <div className="callout callout-warn">
            <IconAlert size={16} />
            <span>{t('The browser could not play this file’s container. Transcript playback controls still work.')}</span>
          </div>
        )}

        <div
          className="scrubber"
          ref={scrubRef}
          role="slider"
          aria-label={t('Player')}
          aria-valuemin={0}
          aria-valuemax={Math.round(dur)}
          aria-valuenow={Math.round(time)}
          aria-disabled={!mediaUrl || failed}
          tabIndex={mediaUrl && !failed ? 0 : -1}
          onKeyDown={(e) => {
            if (!mediaUrl || failed) return;
            if (e.key === 'ArrowLeft') {
              e.preventDefault();
              seekBy(rtl ? 5 : -5);
            } else if (e.key === 'ArrowRight') {
              e.preventDefault();
              seekBy(rtl ? -5 : 5);
            } else if (e.key === 'Home') {
              e.preventDefault();
              seekBy(-1e9);
            } else if (e.key === 'End') {
              e.preventDefault();
              seekBy(1e9);
            }
          }}
          onPointerDown={(e) => {
            if (!mediaUrl || failed) return;
            (e.target as HTMLElement).setPointerCapture?.(e.pointerId);
            setDragging(true);
            applyScrub(e.clientX);
          }}
          onPointerMove={(e) => {
            if (!dragging) return;
            applyScrub(e.clientX);
          }}
          onPointerUp={(e) => {
            if (!dragging) return;
            setDragging(false);
            commitScrub(e.clientX);
          }}
          onPointerCancel={() => setDragging(false)}
        >
          <div className="scrubber-track">
            {markerEls}
            <div className="scrubber-fill" style={{ width: `${pct * 100}%` }} />
            <div className="scrubber-knob" style={{ insetInlineStart: `${pct * 100}%` }} />
          </div>
        </div>

        <div className="player-controls">
          <Button variant="primary" iconOnly round onClick={togglePlay} disabled={!mediaUrl || failed} aria-label={playing ? t('Pause') : t('Play')} title={playing ? t('Pause') : t('Play')}>
            {playing ? <IconPause size={15} /> : <IconPlay size={15} />}
          </Button>
          <Button size="sm" variant="ghost" onClick={() => seekBy(-5)} disabled={!mediaUrl || failed} title="-5 s" aria-label="-5 s">
            −5s
          </Button>
          <Button size="sm" variant="ghost" onClick={() => seekBy(5)} disabled={!mediaUrl || failed} title="+5 s" aria-label="+5 s">
            +5s
          </Button>
          <select
            className="select select-sm"
            style={{ width: 74 }}
            aria-label={t('Speed')}
            title={t('Speed')}
            value={String(rate)}
            onChange={(e) => setRate(Number(e.target.value))}
          >
            {SPEEDS.map((s) => (
              <option key={s} value={s}>
                {s}×
              </option>
            ))}
          </select>
          <span className="player-time">
            {formatClock(time)} / {formatClock(dur)}
          </span>
        </div>
      </div>
    </div>
  );
}

function IconInfoish() {
  return (
    <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" style={{ flex: 'none', marginTop: 2 }}>
      <circle cx="12" cy="12" r="9" />
      <path d="M12 11v5.5M12 7.6v.2" />
    </svg>
  );
}
