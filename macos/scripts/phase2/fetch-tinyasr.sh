#!/bin/bash
# Keep the existing macOS entry point for developers using the Swift build scripts.
set -euo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
exec python3 "$root/scripts/sync-dependencies.py" macos
