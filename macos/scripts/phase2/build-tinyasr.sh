#!/usr/bin/env bash
# Build the pinned TinyASR static library (arm64) through the verified upstream C API.
# Upstream source: vendor/tinyasr-src at commit 39021c5372df3d311c9968583c60331e03ab097b (GPL-3.0-or-later).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/vendor/tinyasr-src"
TARGET_DIR="$ROOT/build/cargo-target"
OUT_LIB="$ROOT/native/vendor/libtinyasr.a"
OUT_PKG="$ROOT/native/vendor/TinyASR"
mkdir -p "$OUT_PKG"

if [ ! -f "$SRC/Cargo.toml" ]; then
  echo "Missing $SRC. Run scripts/phase2/fetch-tinyasr.sh first." >&2
  exit 1
fi

# Apply the recording memory fix to a build copy only. Neither upstream
# sources nor the language models are edited by the build.
PATCH="$ROOT/native/Patches/tinyasr-session.patch"
mkdir -p "$ROOT/build"
WORK="$(mktemp -d "$ROOT/build/tinyasr.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
cd "$SRC"
test "$(shasum -a 256 < src/session.rs | cut -d' ' -f1)" = 1a5e2778bfc1f4bb550ed55d8299c759e45f5fadb90a6ef24c5b940d302b3285
cp -R src include Cargo.toml LICENSE README.md "$WORK/"
if [ -f Cargo.lock ]; then cp Cargo.lock "$WORK/"; fi
cd "$WORK"
patch -s -p1 < "$PATCH"
# The pinned package has no external Rust dependencies.
CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --offline --features c-api
cp "$TARGET_DIR/release/libtinyasr.a" "$OUT_LIB"
shasum -a 256 < "$PATCH" > "$OUT_LIB.patch-sha256"
mkdir -p "$OUT_PKG/include" "$OUT_PKG/lib"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$OUT_PKG/include/"
cp "$OUT_LIB" "$OUT_PKG/lib/"
cp "$SRC/LICENSE" "$OUT_PKG/LICENSE"

echo "Built $OUT_LIB"
lipo -info "$OUT_LIB"
(cd "$OUT_PKG" && shasum -a 256 lib/libtinyasr.a) | tee "$OUT_PKG/libtinyasr.a.sha256"
