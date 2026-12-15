#!/bin/bash
# Runs the test suite. With Command Line Tools only (no Xcode), `swift test` builds the
# tests but silently runs none, because SwiftPM only turns Swift Testing on when it can
# see the framework. Package.swift adds the compile/link paths; this passes the one flag
# SwiftPM's own detection needs.
set -euo pipefail
cd "$(dirname "$0")/.."
CLT_FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
if [ ! -d /Applications/Xcode.app ] && [ -d "$CLT_FRAMEWORKS/Testing.framework" ]; then
  exec swift test -Xswiftc -F"$CLT_FRAMEWORKS" "$@"
fi
exec swift test "$@"
