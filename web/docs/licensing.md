# Web dependencies and redistribution

Goftar Studio is [GPL-3.0-or-later](../LICENSE). Keep the [project notice](../NOTICE), the matching [browser notice](../public/legal/NOTICE.txt) and all [license texts](../public/legal/) with the build. The application and its service worker run locally.

| Component | Origin and license |
| --- | --- |
| TinyASR, TinyLID, TinyPAR and speech packs | [Pinned TinyASR source](https://github.com/dkaraush/tinyasr/tree/39021c5372df3d311c9968583c60331e03ab097b), GPL-3.0-or-later. The [model repository](https://huggingface.co/TelegramMessenger/TinyASR/tree/7a22af6ecb5b28aab96afb92be6b528b079a4d7d) supplies optional downloads. |
| Silero VAD | [Silero Team](https://github.com/snakers4/silero-vad), [MIT](../public/legal/Silero-VAD-MIT.txt). |
| FFmpeg WebAssembly | [ffmpeg.wasm v12.15](https://github.com/ffmpegwasm/ffmpeg.wasm/tree/v12.15) packages `@ffmpeg/core` 0.12.10 ([GPL-2.0-or-later](../public/legal/FFmpeg-GPL-2.0.txt)) and `@ffmpeg/ffmpeg` 0.12.15 ([MIT](../public/legal/ffmpeg-wasm-MIT.txt)). |
| React, React DOM and Scheduler | [React](https://github.com/facebook/react), [MIT](../public/legal/React-MIT.txt). |
| Vazirmatn | [The Vazirmatn Project Authors](https://github.com/rastikerdar/vazirmatn), [SIL OFL 1.1](../public/legal/Vazirmatn-OFL.txt). |
| Test clips | Four [Google FLEURS fixtures](../tests/fixtures/audio/README.md), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The original WAV files are test inputs. |

The [npm lockfile](../package-lock.json) records resolved packages, versions and integrity hashes. Vite, Tailwind CSS, TypeScript, Playwright and Vitest are development tools. Review the dependency graph again if you change the bundle.

## Before distributing a compiled site

The build emits the application source, the TinyASR runtime and model inputs, and the FFmpeg WebAssembly package in three archives under `dist/source/`. The source archive includes the pinned TinyASR Rust code, headers, WebAssembly wrapper and build recipe. Check the generated `SHA256SUMS` and rebuild in an empty folder.

Keep these archives accessible alongside the exact site version. Include any modifications, build scripts and the corresponding sources and licenses for redistributed dependencies. The FFmpeg archive contains the npm runtime files. Separately obtain and retain the matching [ffmpeg.wasm recipe](https://github.com/ffmpegwasm/ffmpeg.wasm/blob/v12.15/Dockerfile), FFmpeg and linked codec sources for that core. The recipe refers to some moving branches. Verify the precise inputs before distributing a compiled site. The native edition uses a different FFmpeg build.

Review the [GNU GPL terms](../LICENSE) and [FFmpeg guidance](https://ffmpeg.org/legal.html) for the distribution you plan. The Git repository excludes downloaded models, the compiled WebAssembly files and the generated site.
