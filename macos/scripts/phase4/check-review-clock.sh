#!/bin/bash
# Host the actual review controller in a separate AppKit test executable.
# Uses the SwiftPM release products already built for goftar-bench on this Mac.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
OUT="$ROOT/build/phase4"
mkdir -p "$OUT/type-cache"
TEMP="$(mktemp -d "$OUT/clock.XXXXXX")"
trap 'rm -rf -- "$TEMP"' EXIT
LIB="$ROOT/native/.build/release"
MAP="$ROOT/native/.build/out/Intermediates.noindex/GeneratedModuleMaps/CTinyASR.modulemap"
if [ ! -s "$LIB/GoftarKit.o" ] || [ ! -s "$MAP" ]; then
    echo "This clock probe needs the Swift 6.4 release products described in docs/phase4/validation.md." >&2
    exit 1
fi

# Swap only the entry point in a disposable copy. The app executable and signed
# bundle under review must remain untouched, even if open at the same time.
sources=()
for f in native/Sources/GoftarStudio/*.swift; do
    [ "${f##*/}" = GoftarApp.swift ] || sources+=("$f")
done
sed '/^@main$/d' native/Sources/GoftarStudio/GoftarApp.swift > "$TEMP/GoftarApp.swift"
swiftc -parse-as-library -j 4 -module-name ReviewControlCheck -D GOFTAR_REVIEW -D GOFTAR_COMPARISON \
  -target arm64-apple-macosx14.0 -I "$LIB" -I native/Sources/CTinyASR/include \
  -Xcc "-fmodule-map-file=$MAP" -L native/vendor -ltinyasr -lsqlite3 -lz \
  -module-cache-path "$OUT/type-cache" scripts/phase4/ReviewClockCheck.swift \
  "$TEMP/GoftarApp.swift" "${sources[@]}" "$LIB/GoftarKit.o" "$LIB/CTinyASR.o" -o "$TEMP/check"
ditto "$LIB/GoftarStudio_GoftarKit.bundle" "$TEMP/GoftarStudio_GoftarKit.bundle"

export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export GOFTAR_FIXTURE_DIR="${GOFTAR_FIXTURES:-$ROOT/../web/tests/fixtures}"
export GOFTAR_SUPPORT_DIR="$TEMP/Library" HOME="$TEMP/Home" CFFIXED_USER_HOME="$TEMP/Home" TMPDIR="$TEMP/Tmp"
mkdir -p "$GOFTAR_SUPPORT_DIR" "$HOME" "$TMPDIR"
sandbox-exec -f scripts/phase4/offline.sb "$TEMP/check" -ApplePersistenceIgnoreState YES \
  | tee "$OUT/review-clock.txt"
grep -qx PASS "$OUT/review-clock.txt"
