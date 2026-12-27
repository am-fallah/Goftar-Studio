# Building Goftar Studio

Run the commands from the repository root unless a step changes directories. A regular Git clone is enough. There are no submodules or Git LFS objects.

| Target | Requirements | Verified build environment |
| --- | --- | --- |
| Both | Git, curl, Python 3.9 or newer, network access for initial setup | Apple Silicon, macOS 27.3.1 |
| Web | Node.js 22.12 or newer and npm | Node.js 26.10.0, npm 11.19.1, Chromium via Playwright 1.66.1 |
| Mac | Apple Silicon, Apple Command Line Tools with SwiftPM, Rust 2024 edition and Cargo | Swift 6.4.4, Rust 1.99.1, arm64, macOS 14 deployment target |

The Swift package declares tools version 5.10. The deployment target and manifest version do not establish that every older OS and toolchain combination has been tested. On a new Mac, use `xcode-select --install` for the Apple tools and install [Rust](https://rustup.rs/) with its default native toolchain. Check `xcrun --find SetFile` and `cargo --version` before packaging.

## Dependencies

```sh
npm ci --prefix web
python3 scripts/sync-dependencies.py all
```

For the Mac alone, skip npm and use `python3 scripts/sync-dependencies.py macos`. For the browser alone, run npm first and use `python3 scripts/sync-dependencies.py web`.

The [synchronizer](../scripts/sync-dependencies.py) downloads the [pinned TinyASR files](../web/upstream/tinyasr.lock.json), including only the two default speech packs. It reuses matching inputs from the other edition. It checks SHA-256 before accepting each file and stops on a mismatched existing input. Move the suspect file aside, review the lock and repeat the command. No account or API key is required.

- **Web** uses `web/vendor/tinyasr`, then runs the existing [sync](../web/scripts/sync-upstream.mjs) and [verification](../web/scripts/verify-assets.mjs) scripts. The WASM builds, model files and npm decoder go under `web/public/`. The checks cover compressed and decoded speech assets as well as [FFmpeg package files](../web/upstream/ffmpeg.lock.json).
- **Mac** uses `macos/vendor/tinyasr-src` and the signed FFmpeg tarball under `macos/ThirdParty/FFmpeg`. The [native reader guide](../macos/ThirdParty/FFmpeg/README.md) includes signature verification and relinking. The Rust build applies the [session patch](../macos/native/Patches/tinyasr-session.patch) to a temporary copy and uses offline Cargo.

All these downloaded and compiled files remain outside Git. Once synchronized, use the existing checkout for offline builds. Installing npm packages, compilers or a Playwright browser on a fresh machine may still require the network.

## Web

```sh
cd web
npm run typecheck
npm test
npm run build
npm run preview
```

Open `http://127.0.0.1:4174`. The build checks types and assets before producing `dist/`. Use `npm run dev` on port 5173 for hot reload. The production preview tests service worker installation and offline behavior. The two ports have separate browser storage. Use the same port when returning to saved projects.

### Browser tests

Keep the preview running. In another terminal, from `web/`, run the following.

```sh
npx playwright install chromium
node scripts/make-fixtures.mjs
npm run test:e2e
```

The generator uses the [public speech fixtures](../web/tests/fixtures/README.md) and the bundled browser decoder. Playwright uses a fake microphone fed with real speech. The tests exercise offline reload, models, editing, exports, audio-track selection, Persian layout and a mobile viewport. They do not measure physical microphone quality.

For a separate read-only connectivity check, run `GOFTAR_LIVE_UPSTREAM=1 npx vitest run tests/unit/upstream-live.test.ts` from `web/`. The standard test command skips these two network checks.

## macOS

From the repository root, build a release with its normal bundle identifier.

```sh
macos/scripts/phase5/package.sh
(cd macos/release/1.0.0 && shasum -a 256 -c SHA256SUMS)
```

The script builds Rust and the media reader, compiles Swift in release mode, assembles and ad-hoc signs the app, audits the bundle and verifies a local DMG. It refuses to overwrite an existing destination. Pass a new directory as the sole argument for another build. See [release and signing notes](RELEASING.md).

### Development and regression tests

From `macos/`, run the development app with a separate defaults domain and library.

```sh
scripts/phase2/build-app.sh
open "build/phase4.1/Goftar Studio.app"
```

The directory names reflect the original build phases. The default development bundle uses `com.goftarstudio.mac.review41`. The release uses `com.goftarstudio.mac`. In the development app, run experiments against disposable inputs.

After building either app, run the offline self-test and interrupted recording checks. The first command prepares a repeated public speech fixture using Node.js alone.

```sh
node ../web/scripts/make-fixtures.mjs --only long
swift build --package-path native -c release --product goftar-bench
scripts/phase4/selftest.sh
scripts/phase4.1/check-recording.sh
```

The recording harness compiles the actual capture pipeline with a test entry point and uses disposable libraries. It relies on the Swift 6.4 build product layout and macOS `sandbox-exec`. The tests interrupt their own child processes and validate recover, reprocess, export, conflicts and damaged journals. Long-duration measurements are opt-in.

For the decoder matrix, generate the browser video fixtures first. Install an FFmpeg command with the encoders listed in [make-fixtures.sh](../macos/scripts/phase4/make-fixtures.sh) for test generation only. Run these commands from `macos/`.

```sh
scripts/phase4/make-fixtures.sh
python3 scripts/phase4/check-media.py
```

The installed application uses its own audio reader. No external FFmpeg executable is needed at runtime.
