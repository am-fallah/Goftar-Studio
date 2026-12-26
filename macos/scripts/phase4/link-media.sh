#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root/build/media-libraries"
grep -q '^#define FFMPEG_LICENSE "LGPL version 2.1 or later"$' config.h
for section in NETWORK PROTOCOLS ENCODERS MUXERS GPL NONFREE; do
  grep -q "^#define CONFIG_${section} 0$" config.h
done
clang -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc -Wall -Werror -Os -Wl,-dead_strip \
  -I. "$root/native/Media/GoftarMedia.m" libavformat/libavformat.a libavcodec/libavcodec.a \
  libswresample/libswresample.a libavutil/libavutil.a -framework Foundation -lz -o GoftarMedia
strip -x GoftarMedia
codesign --force --sign - --timestamp=none GoftarMedia
otool -L GoftarMedia
