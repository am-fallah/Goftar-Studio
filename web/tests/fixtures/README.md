# Test fixtures

Real speech is required to prove that the TinyASR engine works, so the test suites use four short clips from
**Google FLEURS** (`dev` split, CC-BY-4.0 at <https://huggingface.co/datasets/google/fleurs>), extracted from the
public `dev.tar.gz` archives for `fa_ir` and `en_us` and stored here as 16 kHz mono WAV files.

| File | Language | Duration | Reference transcript (`raw`) |
|---|---|---:|---|
| `audio/fa-scientists.wav` | Persian | 6.6 s | به گفته دانشمندان، انفجار ناشی از این برخورد بسیار گسترده بود. |
| `audio/fa-competition.wav` | Persian | 9.5 s | بزرگترین مسابقه سال در ماه دسامبر در زمین‌های چوگان «لاس کانیتاس» اتفاق می‌افتد. |
| `audio/en-satellite.wav` | English | 6.5 s | When you call someone who is thousands of miles away, you are using a satellite. |
| `audio/en-islands.wav` | English | 4.4 s | The east African islands are in the Indian Ocean off the eastern coast of Africa. |

`manifest.json` records for each clip the FLEURS utterance id (`fleursId`), language, duration, `raw` (with
punctuation), `normalized` (lower-cased, unpunctuated), speaker gender and the SHA-256 of the WAV file, plus the
source archive URLs and the CC-BY-4.0 licence link.

Notes:

- The original FLEURS WAVs are IEEE float32. Chromium's fake capture device
  (`--use-file-for-fake-audio-capture`) only accepts integer PCM, so PCM16 conversions are derived at fixture
  generation time rather than stored twice.
- The ASR does not reproduce punctuation or ZWNJ exactly like the FLEURS reference (e.g. it emits `گفته‌ی` as a
  joined form); tests compare through a tolerant matcher (`expectMatches`, word/character distance ≤ 0.12) or
  against an exact expected ASR string recorded for the fixture.
- FLEURS is released under CC-BY-4.0; attribution: "Google FLEURS". The clips are used only as test and benchmark
  input and are not part of the application bundle.

## Generated fixtures

`tests/fixtures/generated/` is **gitignored** and produced by:

```bash
node scripts/make-fixtures.mjs [--only audio|long|video] [--force] [--base <url>]
```

| File | How it is made | Used by |
|---|---|---|
| `fa-scientists.pcm16.wav`, `fa-competition.pcm16.wav`, `en-satellite.pcm16.wav`, `en-islands.pcm16.wav` | Mono 16 kHz PCM16 conversion of the four clips (pure Node). `fa-scientists.pcm16.wav` is the default fake microphone input for the Live page. | live, long-form, offline and other E2E tests |
| `long-fa.wav` | `fa-scientists.wav` repeated 30 times with 0.35 s silences (≈ 208.5 s, 3:28) with Node.js. | `long-form.spec.ts` (checkpoint, progress, cancel, retry, Cancel all) |
| `video-fa.mp4` | Colour test video + AAC audio (H.264 when the core supports it), encoded with the app's own pinned ffmpeg.wasm core (`public/ffmpeg/esm/ffmpeg-core.*`) in headless Chromium. | `video.spec.ts` (native MP4 decode, player, subtitle overlay) |
| `video-fa.mkv` | Same streams in Matroska. | `video.spec.ts` (FFmpeg fallback path) |
| `meeting-2tracks.mkv` | Matroska with two audio tracks: track 0 silence tagged `eng` (default), track 1 the Persian speech tagged `fas`. | `video.spec.ts` (audio-track picker) |

The `video` target needs the preview server (`npm run preview`, default `http://127.0.0.1:4174`) to be
running for the browser-based FFmpeg encoding; `--only audio` and `--only long` use Node.js alone. No system FFmpeg is required.

## Adding a fixture

Keep fixtures small and derived from speech that the bundled packs can transcribe (Persian `fa` or English
`en-ru-uk`) unless a test specifically installs another pack. When adding a clip, add its reference to
`manifest.json` and make comparisons tolerant of the engine's punctuation/ZWNJ differences.
