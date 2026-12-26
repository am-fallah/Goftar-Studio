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

cd "$SRC"
CARGO_TARGET_DIR="$TARGET_DIR" cargo build --release --features c-api
cp "$TARGET_DIR/release/libtinyasr.a" "$OUT_LIB"
mkdir -p "$OUT_PKG/include" "$OUT_PKG/lib"
cp "$SRC/include/tinyasr.h" "$SRC/include/tinylid.h" "$OUT_PKG/include/"
cp "$OUT_LIB" "$OUT_PKG/lib/"
cp "$SRC/LICENSE" "$OUT_PKG/LICENSE"

echo "Built $OUT_LIB"
lipo -info "$OUT_LIB"
(cd "$OUT_PKG" && shasum -a 256 lib/libtinyasr.a) | tee "$OUT_PKG/libtinyasr.a.sha256"
