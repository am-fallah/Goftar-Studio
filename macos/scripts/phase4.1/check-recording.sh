#!/bin/bash
# Compile the real app state and capture pipeline into a local, microphone-free test host.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="$ROOT/build/phase4.1/qa"
mkdir -p "$OUT"
swift build --package-path native -c release --product goftar-bench
LIB="$ROOT/native/.build/release"
MAP="$ROOT/native/.build/out/Intermediates.noindex/GeneratedModuleMaps/CTinyASR.modulemap"
sources=()
for f in native/Sources/GoftarStudio/*.swift; do
    [ "${f##*/}" = GoftarApp.swift ] || sources+=("$f")
done
sed '/^@main$/d' native/Sources/GoftarStudio/GoftarApp.swift > "$OUT/GoftarApp.swift"
swiftc -parse-as-library -j 4 -O -module-name RecordingCheck -D GOFTAR_REVIEW \
  -target arm64-apple-macosx14.0 -I "$LIB" -I native/Sources/CTinyASR/include \
  -Xcc "-fmodule-map-file=$MAP" -L native/vendor -ltinyasr -lsqlite3 -lz \
  -module-cache-path "$OUT/type-cache" scripts/phase4.1/RecordingChecks.swift \
  "$OUT/GoftarApp.swift" "${sources[@]}" "$LIB/GoftarKit.o" "$LIB/CTinyASR.o" -o "$OUT/check"
ditto "$LIB/GoftarStudio_GoftarKit.bundle" "$OUT/GoftarStudio_GoftarKit.bundle"
if [ "${1:-}" = --compile-only ]; then exit 0; fi
python3 scripts/phase4.1/check-recording.py "$@"
