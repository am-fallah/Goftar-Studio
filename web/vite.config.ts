import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
// @ts-expect-error -- plain ESM build plugin (no type declarations needed)
import { pwaPlugin } from './scripts/vite-plugin-pwa.mjs';

// Cross-origin isolation unlocks SharedArrayBuffer, which TinyASR's multi-threaded WASM build needs.
const isolationHeaders: Record<string, string> = {
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Embedder-Policy': 'require-corp',
  'Cross-Origin-Resource-Policy': 'same-origin',
};

export default defineConfig({
  plugins: [react(), tailwindcss(), pwaPlugin({ runtimeCacheKey: '1' })],
  server: { headers: isolationHeaders, host: '127.0.0.1', port: 5173 },
  preview: { headers: isolationHeaders, host: '127.0.0.1', port: 4173 },
  // @ffmpeg/ffmpeg creates its own module worker via `new Worker(new URL('./worker.js', import.meta.url))`.
  // Excluding it from dependency pre-bundling lets Vite handle that worker correctly.
  optimizeDeps: { exclude: ['@ffmpeg/ffmpeg'] },
  worker: { format: 'es' },
  build: {
    target: 'es2022',
    sourcemap: false,
    chunkSizeWarningLimit: 1200,
  },
  test: {
    include: ['tests/unit/**/*.test.ts'],
    environment: 'node',
    reporters: ['default'],
  },
} as Parameters<typeof defineConfig>[0]);
