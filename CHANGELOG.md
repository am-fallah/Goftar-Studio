# Changelog

The Git tags identify source snapshots. Web and macOS have independent version numbers.

## macOS 1.0.0 RC1 · Carbon · 2026-12-27

`macos-v1.0.0-rc.1`

- **Native foundation, December 26.** Connected SwiftUI and AppKit to TinyASR through a C interface. Added a local library, model installation and transcript exports.
- **Editing and media.** Added clipboard profiles, audio-track selection, a standalone FFmpeg audio reader and playback in Transcript Studio. Refined mixed Persian and English editing, subtitle timings and model rollback.
- **Recording reliability.** Drove the waveform from captured samples, bounded session memory and added recovery of interrupted recordings from local audio and confirmed text.
- **RC1 packaging.** Added the final application icon and Finder installer layout, strict bundle checks and a companion source archive. Local builds use ad-hoc signing.

## Web 2.0.0 · Graphite · 2026-12-25

`web-v2.0.0`

- Introduced the Graphite interface across Home, Live, file transcription, Projects, Models, Settings and the transcript editor.
- Refined live recording controls, waveforms, Persian layout, mobile navigation and manual model updates. Retained the existing speech engine, project storage and export formats.

## Web 1.0.0 · 2026-12-25

`web-v1.0.0`

- Established browser-based live and file transcription, local projects, editable transcripts, timed subtitles and offline operation with TinyASR WebAssembly.

## Source provenance

The unified repository retains source changes from the two development histories under `web/` and `macos/`. The imported commits have new IDs because paths and tracked inputs changed. The original source references below identify the approved snapshots independently of the public tags.

| Edition | Original reference | Original commit |
| --- | --- | --- |
| Web 1 | `v1.0.0` | `5f83b46b494c965c82bcdde22ab9ec0c88e33f95` |
| Web 2 | `v2.0.0` | `4b7345d907fc3375bd8056adf152e4a226cb9955` |
| macOS RC1 | `v1.0.0-rc.1` | `97c7648d57cb17b5c63c820f17c323b03fd4c3e1` |

The Web 1 tag uses the matching pre-Graphite code baseline. The active platform tags share the unified checkout so either edition has the same dependency and test instructions.
