// Build-time plugin: emits a versioned service worker with an explicit precache manifest and injects a strict CSP.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { writeSourceArchives } from './source-archive.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const sha256 = (data) => crypto.createHash('sha256').update(data).digest('hex');

/** Files in dist/ that belong to the app shell precache. Language packs (/models/*.tzf.gz) and screenshots are excluded. */
function collectPrecache(distDir) {
  const skipDirs = new Set(['ffmpeg', 'screenshots', 'docs', 'source']);
  const skipExt = new Set(['.map', '.txt', '.md']);
  const out = [];
  const walk = (dir, rel) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const r = rel ? `${rel}/${entry.name}` : entry.name;
      if (entry.isDirectory()) {
        if (!rel && skipDirs.has(entry.name)) continue;
        walk(path.join(dir, entry.name), r);
      } else {
        if (r === 'sw.js' || /^models\/.*\.tzf\.gz$/.test(r)) continue;
        if (skipExt.has(path.extname(entry.name))) continue;
        out.push(r);
      }
    }
  };
  walk(distDir, '');
  return out.sort();
}

export function pwaPlugin(options = {}) {
  const runtimeCacheKey = options.runtimeCacheKey || '1';
  let outDir = 'dist';
  let publicDir = 'public';
  return {
    name: 'goftar-pwa',
    apply: 'build',
    enforce: 'post',
    configResolved(config) {
      outDir = path.resolve(config.root, config.build.outDir);
      publicDir = path.resolve(config.root, config.publicDir);
    },
    transformIndexHtml: {
      order: 'post',
      handler(html, ctx) {
        if (ctx.server) return html;
        const hashes = [];
        const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g;
        let m;
        while ((m = re.exec(html))) hashes.push(`'sha256-${crypto.createHash('sha256').update(m[1]).digest('base64')}'`);
        const csp = [
          "default-src 'self'",
          `script-src 'self' 'wasm-unsafe-eval' blob: ${hashes.join(' ')}`.trim(),
          "worker-src 'self' blob:",
          "style-src 'self' 'unsafe-inline'",
          "img-src 'self' data: blob:",
          "media-src 'self' blob:",
          "font-src 'self' data:",
          // Model downloads may come from the built-in mirrors (HTTPS) or a user-configured self-hosted mirror.
          "connect-src 'self' blob: data: https: http:",
          "frame-src 'none'",
          "object-src 'none'",
          "base-uri 'self'",
          "form-action 'none'",
        ].join('; ');
        return html.replace('<!--CSP-->', `<meta http-equiv="Content-Security-Policy" content="${csp}" />`);
      },
    },
    closeBundle() {
      if (!fs.existsSync(outDir)) return;
      // GPL-3.0-or-later: ship the corresponding source next to the built app on the same static host.
      const sourceArchives = writeSourceArchives(path.resolve(here, '..'), path.join(outDir, 'source'));
      this.info?.(`GPL source archives emitted (${sourceArchives.map((a) => `${a.name}: ${(a.bytes / 1e6).toFixed(1)} MB`).join(', ')})`);
      const files = collectPrecache(outDir);
      const manifest = {};
      const urls = [];
      for (const f of files) {
        const abs = path.join(outDir, f);
        if (!fs.statSync(abs).isFile()) continue;
        const h = sha256(fs.readFileSync(abs));
        manifest[`/${f}`] = h;
        urls.push(`/${f}`);
      }
      // Navigation fallback: the app shell is served for any route; also precache the root path.
      urls.push('/');
      const version = sha256(JSON.stringify(manifest)).slice(0, 12);
      const template = fs.readFileSync(path.join(here, '../src/sw/service-worker.template.js'), 'utf8');
      const sw = template
        .replaceAll('__VERSION__', version)
        .replaceAll('__RUNTIME_CACHE__', runtimeCacheKey)
        .replace('__PRECACHE__', JSON.stringify(urls, null, 2));
      fs.writeFileSync(path.join(outDir, 'sw.js'), sw);
      const totalBytes = files.reduce((s, f) => s + fs.statSync(path.join(outDir, f)).size, 0);
      this.info?.(`PWA: sw.js generated (version ${version}, ${urls.length} precache entries, ${(totalBytes / 1e6).toFixed(1)} MB)`);
    },
  };
}
