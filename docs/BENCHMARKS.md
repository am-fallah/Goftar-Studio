# Measured performance

## Recognition time

A comparison on December 26, 2026 used an Apple M3 with 16 GB of RAM running macOS 27.3.1. The native side was the early arm64 development engine in `goftar-bench`. The browser side was Graphite’s production worker running in cross-origin-isolated Chromium. These are historical engine measurements, not timings of the RC1 user interface.

Both ran TinyASR API 10 with four threads, beam width 2, the same speech packs and mono 16 kHz audio in 80,000-sample chunks. The clock ran from the first audio submission to delivery of the final result. It included worker messaging and excluded audio decoding, WebAssembly initialization and model loading. The table shows medians in milliseconds for public test inputs.

| Input | Audio | Runs per edition | Native | Chromium |
| --- | ---: | ---: | ---: | ---: |
| Persian, scientists | 6.60 s | 3 | 124 ms | 197 ms |
| Persian, competition | 9.54 s | 3 | 133 ms | 267 ms |
| English, islands | 4.44 s | 3 | 36 ms | 57 ms |
| English, satellite | 6.54 s | 3 | 52 ms | 68 ms |
| Persian, English, Persian | 20.58 s | 3 | 294 ms | 607 ms |
| Repeated Persian | 208.50 s | 2 | 2,561 ms | 5,415 ms |

The first four inputs are from [Google FLEURS](../web/tests/fixtures/audio/README.md). The mixed sample concatenated scientists, islands and competition. The [fixture generator](../web/scripts/make-fixtures.mjs) repeats the scientists sample 30 times with 350 ms of silence per repetition. The long row is a throughput check on repetitive speech. Both engines produced the same 330 word tokens, with small timing and formatting differences.

## Recognition errors

A separate run on December 25, 2026 used the single-threaded relaxed-SIMD WebAssembly build in Node.js 26.10.0 on Apple M3. The balanced profile used beam width 2. Word error rate counts substitutions, insertions and deletions relative to reference words. Character error rate uses characters instead.

| FLEURS development subset | Clips | Audio | Word errors | Character errors |
| --- | ---: | ---: | ---: | ---: |
| Persian | 14 | 191.34 s | 32 / 299 (10.70%) | 28 / 1,239 (2.26%) |
| US English | 14 | 110.10 s | 21 / 253 (8.30%) | 41 / 1,251 (3.28%) |

The sample is small. The Persian subset contains only male speakers. These rates say little about overlapping voices, spontaneous conversations, accents or noisy rooms. They do not measure other packs. Use the [corpus fetcher](../web/scripts/fetch-bench-corpus.py) and [benchmark runner](../web/scripts/bench-native.mjs) to evaluate another machine. The runner’s historical filename refers to Node.js and WebAssembly.

## Recording recovery

A separate native test fed one hour of repeated speech through the [recording harness](../macos/scripts/phase4.1/RecordingChecks.swift). Sampled peak resident memory during reprocessing was 223.1 MiB. This measures a test host, not total system use or a physical one-hour microphone session. The default [regression commands](BUILDING.md) use shorter interruption tests.
