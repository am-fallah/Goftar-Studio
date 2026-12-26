#!/bin/bash
# Developer-only encoder. Inputs are small, read-only speech fixtures. Nothing
# in this directory goes into the application or the review package.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIX="${GOFTAR_FIXTURES:-$ROOT/../web/tests/fixtures}"
OUT="$ROOT/build/phase4/fixtures"
mkdir -p "$OUT"
cd "$OUT"
encode() { "${GOFTAR_TEST_ENCODER:-ffmpeg}" -nostdin -hide_banner -loglevel error -y "$@"; }
fa="$FIX/audio/fa-scientists.wav"
en="$FIX/audio/en-islands.wav"
video="$FIX/generated/video-fa.mp4"
for codec in aac ac3 eac3 flac libmp3lame libopus pcm_s16le; do
  encode -i "$video" -map 0:v:0 -map 0:a:0 -c:v copy -ar 48000 -c:a "$codec" "$codec.mkv"
done
encode -i "$video" -c:v copy -c:a pcm_s16le pcm.avi
encode -i "$video" -c:v mpeg4 -c:a libmp3lame mp3.avi
encode -i "$video" -c:v copy -ar 48000 -c:a ac3 ac3.ts
encode -i "$video" -c copy aac.ts
encode -i "$video" -c:v copy -ar 48000 -c:a mp2 mp2.ts
encode -i "$video" -c:v libvpx-vp9 -b:v 100k -c:a libopus opus.webm
encode -i opus.webm -c:v copy -ac 2 -c:a vorbis -strict experimental vorbis.webm
encode -i "$fa" -c:a libopus speech.opus
encode -i "$fa" -ac 2 -c:a vorbis -strict experimental vorbis.ogg
encode -i "$fa" -c:a libopus speech.ogg
encode -i "$fa" -c:a aac speech.m4a
encode -i "$fa" -c:a libmp3lame speech.mp3
encode -i "$fa" -c:a flac speech.flac
encode -i "$fa" -c:a pcm_s16be speech.aiff
encode -i "$video" -c copy speech.mov
encode -i "$video" -an -c:v copy video-only.mkv
encode -i "$video" -i "$en" -map 0:v -map 0:a -map 1:a -c:v copy -c:a aac \
  -metadata:s:a:0 language=fas -metadata:s:a:1 language=eng -disposition:a:0 0 -disposition:a:1 default bilingual.mp4
encode -i bilingual.mp4 -map 0 -c copy -metadata:s:a:0 title='فارسی' -metadata:s:a:1 title='English' bilingual.mkv
encode -i "$video" -itsoffset 1.25 -i "$fa" -map 0:v -map 1:a -c:v copy -c:a flac delayed.mkv
encode -i "$video" -itsoffset 1.25 -i "$fa" -map 0:v -map 1:a -c:v copy -c:a aac delayed.mp4
cp -f flac.mkv 'نمونه جابه‌جا شده 01.wav'
printf 'This is not a media container.\n' > malformed.mkv
head -c 128 aac.mkv > truncated.mkv
: > empty.mov
encode -stream_loop 17 -i "$FIX/generated/long-fa.wav" -t 3600 -c:a aac -b:a 36k hour.m4a
encode -i hour.m4a -c copy hour.mkv
