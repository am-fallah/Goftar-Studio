#!/usr/bin/env bash
# Reproducibly fetch the pinned TinyASR upstream source and the model files needed for the built-in
# Persian v2 engine. The source is vendored into the repository; model binaries are not committed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/vendor/tinyasr-src"
REF="39021c5372df3d311c9968583c60331e03ab097b"

if [ ! -f "$SRC/Cargo.toml" ]; then
  mkdir -p "$ROOT/vendor"
  git clone https://github.com/dkaraush/tinyasr.git "$SRC"
  git -C "$SRC" checkout "$REF"
  rm -rf "$SRC/.git"
fi

# Upstream model files used by the built-in engine (Persian v2 + helper assets).
MODELS="$SRC/models"
NEED=(fa.tzf.gz en-ru-uk.tzf.gz en-fa.tzf.gz silero_vad.onnx.gz tinypar.tpar.gz tinylid.bin.gz)
if [ ! -f "$MODELS/fa.tzf.gz" ]; then
  echo "Fetching model files into $MODELS"
  mkdir -p "$MODELS"
  for f in "${NEED[@]}"; do
    [ -f "$MODELS/$f" ] || curl -fL --retry 3 -o "$MODELS/$f" "https://huggingface.co/TelegramMessenger/TinyASR/resolve/7a22af6ecb5b28aab96afb92be6b528b079a4d7d/models/$f"
  done
fi
ls -la "$MODELS/fa.tzf.gz" "$MODELS/silero_vad.onnx.gz" "$MODELS/tinypar.tpar.gz" "$MODELS/tinylid.bin.gz"
