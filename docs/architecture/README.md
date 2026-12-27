# Architecture

The browser and Mac editions share a speech engine, model definitions and audio conventions. Each has its own user interface, storage and project format. No Goftar application server sits between the recorder and the editor.

## From sound to text

1. **Capture or decode.** A microphone or selected audio track produces mono 16 kHz samples. [Media paths](MEDIA.md) describe native and fallback decoding.
2. **Choose a model.** Manual selection fixes the language. Automatic mode uses TinyLID to help select among available languages. Silero VAD detects speech activity. Detection quality depends on the audio and available [packs](../MODELS.md).
3. **Recognize.** TinyASR supplies time-aligned pieces. Live text can change until confirmed. The client joins pieces into words and paragraphs and retains the original recognition result.
4. **Edit and export.** Editors store corrections separately from the original text. Subtitle cues can be regenerated or edited. Text exports can include speaker labels entered by the user. Subtitle formats use timed cues.

## Web · Graphite

[React pages](../../web/src/pages/) call the [file and live controllers](../../web/src/lib/asr/). The [engine workers](../../web/src/lib/engine/) keep inference away from the UI thread. The loader chooses between four WebAssembly builds based on SIMD capabilities, thread settings and shared memory. Multi-threaded recognition requires cross-origin isolation. Without it, the single-threaded build is available.

The file queue feeds audio to the worker in five-second chunks with backpressure. It checkpoints partial results in [IndexedDB](../../web/src/lib/projects/store.ts). Retrying starts a file again. Live microphone audio resides in memory until completion, when the user can download a WAV. Optional browser file storage uses the Origin Private File System for media.

The [service worker](../../web/src/sw/service-worker.template.js) precaches the app shell, runtime and helper models. It caches the local decoder and bundled pack downloads on demand. Installed models live in a separate database. A different origin, port or browser profile has different storage.

## macOS · Carbon

The [Swift package](../../macos/native/Package.swift) builds the SwiftUI and AppKit [application](../../macos/native/Sources/GoftarStudio/), [GoftarKit](../../macos/native/Sources/GoftarKit/) and a command-line test host. [CTinyASR](../../macos/native/Sources/CTinyASR/) exposes the upstream C interface to Swift. The native session patch limits retained audio during long turns. The original source stays unchanged in the dependency directory.

The [library](../../macos/native/Sources/GoftarKit/ProjectStore.swift) uses SQLite. Models, managed media, settings and recovery data live under `~/Library/Application Support/Goftar Studio/`. Development builds use a separate library. A [transcript backup](../../macos/native/Sources/GoftarKit/ProjectArchive.swift) keeps edits, timings and cues. It excludes media and imports as a new project.

The [recording journal](../../macos/native/Sources/GoftarKit/RecordingJournal.swift) writes audio and confirmed text during a take. The [recovery controller](../../macos/native/Sources/GoftarStudio/AppState+Recovery.swift) can save those words, reprocess the audio or export it. A sudden interruption can lose the tail. Export audio before discarding a damaged or incomplete take.

## Source boundaries

The [build guide](../BUILDING.md) separates downloadable dependencies from tracked inputs. The application bundle contains the reader, speech models, fonts, original Ink bitmaps, localized strings, icon and notices. Release builds exclude development capture controls. Neither edition needs the other running.
