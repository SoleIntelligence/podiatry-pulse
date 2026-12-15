#!/usr/bin/env bash
# Tests every built-in source and monitored page against the live internet and prints a report.
# Optional: export CONGRESS_API_KEY / LEGISCAN_API_KEY / NCBI_API_KEY first.
set -euo pipefail
cd "$(dirname "$0")/.."
swift run -c release pulse-cli verify | tee docs/source-verification.txt
