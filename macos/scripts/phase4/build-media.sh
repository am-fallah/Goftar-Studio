#!/bin/bash
# Build the arm64 audio-only fallback from the signed, unmodified FFmpeg release.
# Use an in-tree, relative build because upstream makefiles split paths on spaces.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C MACOSX_DEPLOYMENT_TARGET=14.0
root="$(cd "$(dirname "$0")/../.." && pwd)"
version=9.1
archive="ffmpeg-$version.tar.xz"
sha=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
source_dir="$root/ThirdParty/FFmpeg"
mode="${1:-libraries}"
case "$mode" in
  libraries) options=(--disable-programs --disable-avfilter --disable-swscale) ;;
  comparison) options=(--enable-ffmpeg --enable-ffprobe --disable-ffplay --enable-protocol=file,pipe --enable-muxer=pcm_f32le --enable-encoder=pcm_f32le --enable-filter=aresample) ;;
  *) echo "Use libraries or comparison" >&2; exit 2 ;;
esac
mkdir -p "$source_dir" "$root/build/media-$mode"
cd "$source_dir"
if [ ! -f "$archive" ]; then
  curl -fLSs --proto '=https' --retry 3 "https://ffmpeg.org/releases/$archive" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 -c -
cd "$root/build/media-$mode"
# Refresh upstream inputs, including after a version change.
# Keep the signed tarball and all pre-existing development inputs intact.
tar -xf "$source_dir/$archive" --strip-components=1

./configure --prefix=/ --arch=arm64 --target-os=darwin --cc=clang \
  --extra-cflags='-arch arm64 -mmacosx-version-min=14.0' --extra-ldflags='-arch arm64 -mmacosx-version-min=14.0 -Wl,-dead_strip' \
  --disable-everything --disable-autodetect --disable-network --disable-doc --disable-debug \
  --disable-shared --enable-static --enable-small --disable-avdevice --disable-iconv --enable-zlib \
  --enable-demuxer=matroska,avi,mpegts,mpegps,mov,ogg,wav,aiff,flac,mp3,aac,ac3,eac3,dts,asf,flv \
  --enable-parser=aac,aac_latm,ac3,dca,flac,mpegaudio,opus,vorbis \
  --enable-decoder=aac,aac_latm,alac,ac3,eac3,dca,flac,mp1float,mp2float,mp3float,opus,vorbis,wmav1,wmav2 \
  --enable-decoder=pcm_u8,pcm_s8,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_f64be,pcm_alaw,pcm_mulaw,adpcm_ima_wav,adpcm_ms \
  "${options[@]}"
make -j"${GOFTAR_BUILD_JOBS:-4}"
if [ "$mode" = libraries ]; then
  "$root/scripts/phase4/link-media.sh"
  shasum -a 256 < "$root/scripts/phase4/build-media.sh" > .goftar-build
fi
