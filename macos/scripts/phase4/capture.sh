#!/bin/bash
# Developer-only, native AppKit snapshots and assertions. Never point at the owner's library.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
MODE="${1:-phase4-live}"
case "$MODE" in
    phase4-live|phase4-studio|phase4-settings|phase4-models|phase4-surfaces|phase4-metrics|waves|wave-stills|motion|phase3) ;;
    *) echo "Unknown capture mode $MODE" >&2; exit 2 ;;
esac
WORK="$ROOT/build/phase4"
mkdir -p "$WORK"
APP="${GOFTAR_TEST_APP:-$ROOT/build/Goftar Studio.app}/Contents/MacOS/GoftarStudio"
export GOFTAR_FIXTURE_DIR="${GOFTAR_FIXTURES:-$ROOT/../web/tests/fixtures}"
export GOFTAR_TEST_MEDIA="$WORK/fixtures"
GOFTAR_SUPPORT_DIR="$(mktemp -d "$WORK/gui-$MODE.XXXXXX")"
export GOFTAR_SUPPORT_DIR
# The JSON and native windows are retained. The isolated test library is disposable.
trap 'rm -rf -- "$GOFTAR_SUPPORT_DIR/models" "$GOFTAR_SUPPORT_DIR/media" "$GOFTAR_SUPPORT_DIR/Temporary"' EXIT
export HOME="$GOFTAR_SUPPORT_DIR/Home" CFFIXED_USER_HOME="$GOFTAR_SUPPORT_DIR/Home"
export TMPDIR="$GOFTAR_SUPPORT_DIR/Temporary"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
OUT="$GOFTAR_SUPPORT_DIR/Captures"
mkdir -p "$HOME" "$TMPDIR" "$OUT"
test -x "$APP"
test -s "$GOFTAR_FIXTURE_DIR/audio/fa-scientists.wav"
if [ "$MODE" = phase4-surfaces ] || [ "$MODE" = phase4-studio ]; then test -s "$GOFTAR_TEST_MEDIA/bilingual.mkv"; fi
printf 'Captures are in %s\n' "$OUT"
cd "$HOME"
if [ -n "${GOFTAR_TEST_APP:-}" ]; then
    PROFILE="$(cat "$ROOT/scripts/phase4/offline.sb" "$ROOT/scripts/phase4/isolated.sb")"
    RUNNER=(sandbox-exec -D "SOURCE=$ROOT/native" -D "VENDOR=$ROOT/vendor" -D "THIRD=$ROOT/ThirdParty"
        -D "APP=$ROOT/build/Goftar Studio.app" -D "STANDARD=$WORK/standard" -D "MODELS=$ROOT/build/models"
        -D "LIBS=$ROOT/build/media-libraries" -D "CLI=$ROOT/build/media-comparison" -p "$PROFILE")
else
    RUNNER=(sandbox-exec -f "$ROOT/scripts/phase4/offline.sb")
fi
"${RUNNER[@]}" "$APP" --snapshot "$OUT" --snapshot-mode "$MODE" -ApplePersistenceIgnoreState YES
case "$MODE" in
    phase4-*) test -s "$OUT/checks.json" ;;
esac
