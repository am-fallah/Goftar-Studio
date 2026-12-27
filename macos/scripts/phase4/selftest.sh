#!/bin/bash
# Keep all mutable data private to the test, including model backups and preferences.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
mkdir -p build/phase4.1
FIXTURES="${GOFTAR_FIXTURES:-$ROOT/../web/tests/fixtures}"
export GOFTAR_TEST_FA_WAV="$FIXTURES/audio/fa-scientists.wav"
export GOFTAR_TEST_LONG_WAV="$FIXTURES/generated/long-fa.wav"
test -s "$GOFTAR_TEST_FA_WAV"
test -s "$GOFTAR_TEST_LONG_WAV"
GOFTAR_SUPPORT_DIR="$(mktemp -d "$ROOT/build/phase4.1/selftest.XXXXXX")"
export GOFTAR_SUPPORT_DIR
trap 'rm -rf -- "$GOFTAR_SUPPORT_DIR"' EXIT
export HOME="$GOFTAR_SUPPORT_DIR" CFFIXED_USER_HOME="$GOFTAR_SUPPORT_DIR" TMPDIR="$GOFTAR_SUPPORT_DIR"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
sandbox-exec -f scripts/phase4/offline.sb native/.build/release/goftar-bench store selftest > build/phase4.1/selftest.json
python3 - <<'PY'
import json
d=json.load(open("build/phase4.1/selftest.json"))
assert d['ok'] and d['failed']==0 and d['checks']>=210
print(d['checks'],'passed')
PY
