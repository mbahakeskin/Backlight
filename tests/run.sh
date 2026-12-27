#!/bin/bash
# The logic that needs no window, checked from a terminal: tests/run.sh. The sources themselves are compiled with
# tests/logic/*.swift (stand-ins for what they lean on are in Stubs.swift) into a small program that runs the checks.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
SOURCES=(Store WeightyWords Engine LinkCleaner Webmail HLS MP4Probe QueryItems OtherScreen)
swiftc -Onone -swift-version 6 -default-isolation MainActor -enable-upcoming-feature InferIsolatedConformances \
  -target arm64-apple-macos27.0 $(printf 'Sources/Backlight/%s.swift ' "${SOURCES[@]}") tests/logic/*.swift -o "$OUT/tests"
"$OUT/tests"
