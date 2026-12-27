# Native audio reader

[GoftarMedia](../../native/Media/GoftarMedia.m) is a separate Objective-C program licensed under LGPL-2.1-or-later. It links static libraries from the unmodified [FFmpeg 9.1 source](https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz). The application passes file descriptors to the reader. It does not need a system FFmpeg command at runtime.

The repository includes the upstream detached signature and public release verification key. From the repository root, `python3 scripts/sync-dependencies.py macos` fetches the source archive and checks its SHA-256. To also verify the signature, compare the fingerprint with the [FFmpeg release page](https://ffmpeg.org/download.html#releases) and run the following with GnuPG installed.

```sh
cd macos/ThirdParty/FFmpeg
export GNUPGHOME="$(mktemp -d)"
gpg --no-options --batch --import ffmpeg-devel.asc
gpg --no-options --batch --status-fd=1 --verify ffmpeg-9.1.tar.xz.asc ffmpeg-9.1.tar.xz
```

The expected `VALIDSIG` fingerprint is `FCF986EA15E6E293A5644F10B4322F04D67658D8`. The tarball SHA-256 is `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`.

## Build and relink

From `macos/` on Apple Silicon, run [build-media.sh](../../scripts/phase4/build-media.sh) to extract, configure, compile and link the reader. For changes to the extracted library source, work in `build/media-libraries/`, run `make` there, then run [link-media.sh](../../scripts/phase4/link-media.sh) from `macos/`. The full build script extracts the original source again.

The link script checks that network protocols, muxers, encoders, GPL-only options and nonfree components are disabled. Configuration and component lists remain in the build directory. The local companion archive contains this recipe, reader source, exact FFmpeg tarball, signature, public key and [license texts](../../native/Resources/legal/). Retain that material and any modifications with a redistributed helper. See [FFmpeg licensing](https://ffmpeg.org/legal.html).
