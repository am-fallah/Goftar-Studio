// Auto-growing textarea used by the transcript and subtitle editors.

import { useLayoutEffect, useRef, type TextareaHTMLAttributes } from 'react';

export function AutoTextarea({
  value,
  onChange,
  className,
  style,
  resizeKey,
  ...rest
}: Omit<TextareaHTMLAttributes<HTMLTextAreaElement>, 'value' | 'onChange'> & {
  value: string;
  onChange: (value: string, el: HTMLTextAreaElement) => void;
  /** Any value that changes the rendered height (font size, direction, etc.) */
  resizeKey?: string | number;
}) {
  const ref = useRef<HTMLTextAreaElement>(null);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    el.style.height = 'auto';
    const next = Math.max(el.scrollHeight + 2, 24);
    el.style.height = `${next}px`;
  }, [value, resizeKey]);
  return (
    <textarea
      {...rest}
      ref={ref}
      rows={1}
      value={value}
      onChange={(e) => onChange(e.target.value, e.target)}
      className={className}
      style={{ ...style, overflow: 'hidden' }}
    />
  );
}
