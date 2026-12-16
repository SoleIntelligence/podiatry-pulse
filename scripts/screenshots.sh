#!/bin/bash
# Renders Today, the All Intelligence grid, a reader view, Organizations, Sources and Research in light and dark
# into docs/screenshots/, using the app's offscreen snapshot mode. Reads your local database; changes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product PodiatryPulse
OUT="${1:-$PWD/docs/screenshots}"
mkdir -p "$OUT"
.build/release/PodiatryPulse --snapshot "$OUT"
ls -1 "$OUT"
