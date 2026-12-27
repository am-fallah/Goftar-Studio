# Audio and video inputs

Choose a local file containing speech. For a multilingual video, select the desired audio track first. Transcription uses the soundtrack. The availability of a video preview is a separate question.

## macOS

[AudioDecoder](../../macos/native/Sources/GoftarKit/AudioDecoder.swift) tries AVFoundation. For unsupported or incomplete tracks, [MediaReader](../../macos/native/Sources/GoftarKit/MediaReader.swift) runs the signed [GoftarMedia](../../macos/native/Media/GoftarMedia.m) helper on local file descriptors. The helper decodes audio only and has network protocols disabled.

These combinations were exercised on Apple Silicon with macOS 27.3.1. Another OS can choose a different reader.

| Container | Audio tested | Observed reader |
| --- | --- | --- |
| WAV, AIFF | Linear PCM | Native |
| MP3, FLAC | MP3, FLAC | Native |
| MP4, MOV, M4A | AAC | Native |
| Ogg, Opus | Vorbis, Opus | Native |
| MPEG transport stream | AAC, MP2, AC-3 | Native |
| MKV | AAC, AC-3, E-AC-3, FLAC, MP3, Opus, PCM S16LE | Bundled |
| AVI | MP3, PCM S16LE | Bundled |
| WebM | Opus, Vorbis | Bundled |

The [test matrix](../../macos/scripts/phase4/check-media.py) also checks track choice, delayed soundtracks, missing audio, invalid files, cancellation and retry. Decoded imports use temporary disk space of about 230 MB per hour for mono Float32 audio at 16 kHz. Leave additional space for the original media, library and exports.

## Web

The [decoder](../../web/src/lib/audio/decode.ts) has three paths.

- WAV can use a direct PCM or float parser.
- Browser-supported audio can use Web Audio. Examples include MP3, M4A, AAC, MP4, MOV, FLAC, Ogg, Opus, AIFF and WebM, depending on the browser and codec.
- [ffmpeg.wasm](../../web/src/lib/audio/ffmpeg.ts) handles formats such as MKV, AVI and MPEG-TS, unsupported native inputs and explicitly selected tracks. Use **Inspect tracks** to choose a stream.

The [Chromium tests](../../web/tests/e2e/video.spec.ts) cover MP4 playback with subtitle overlay, MKV extraction and two-track MKV selection. The decoder downloads about 32 MB on first fallback use. Once cached, it can work offline. The browser may retain the input and decoded samples in memory. Split very long files if memory is limited.

## Exports

Both editions write TXT, Markdown, JSON and CSV for transcript workflows, plus SRT, WebVTT and SBV for captions. An exported subtitle file is separate from the video. Use project backup or project export to preserve editable state, and keep the original media. Cross-edition project import is unverified.

An extension alone does not guarantee decoding. Protected files, arbitrary damaged streams and videos without audio are unsuitable for transcription. Neither edition translates speech or automatically assigns speaker identities.
