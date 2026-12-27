# Goftar Studio Web 2.0.0

Graphite runs [TinyASR](https://github.com/dkaraush/tinyasr) in WebAssembly. Record from a microphone or choose local media, review the words and timing, then export a transcript or subtitles. The production build includes an offline service worker and a local [FFmpeg](https://github.com/ffmpegwasm/ffmpeg.wasm/tree/v12.15) decoder.

## From the source repository

Use Node.js 22.12 or later, npm, Python 3.9 or later and curl. Start inside `web/`.

```sh
npm ci
python3 ../scripts/sync-dependencies.py web
npm run build
npm run preview
```

Open `http://127.0.0.1:4174`. Use the same origin and browser profile each time to keep access to projects. Install the packs you need in **Models**. Before disconnecting, run a sample of each media type you expect to use. The browser caches the fallback decoder on first use.

For development run `npm run dev`. Use `npm test` for the unit suite. After installing Playwright Chromium with `npx playwright install chromium`, keep the production preview running, then run `node scripts/make-fixtures.mjs` and `npm run test:e2e` in a second terminal.

## From a production source archive

Extract all three matching archives into one empty folder. They include the browser runtime, model files, decoder and matching project files. Run `npm ci`, `npm run build` and `npm run preview` there. This path does not require the repository's top-level setup script.

## Credits

Developed by AmirMohammad Fallah, [a.m.fallah@aol.com](mailto:a.m.fallah@aol.com). Goftar Studio is distributed under [GPL-3.0-or-later](LICENSE). See [NOTICE](NOTICE) and [dependency and redistribution notes](docs/licensing.md).
