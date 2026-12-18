#!/bin/bash
# Compile the same AppKit driver used by the editor and capture viewer.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work="$(mktemp -d "$PWD/build/playback-check.XXXXXXXX")"
cleanup() {
    rm -f "$work/check"
    rmdir "$work"
}
trap cleanup EXIT
xcrun swiftc -swift-version 6 -parse-as-library App/PlaybackDisplayLink.swift \
    Tests/Runtime/PlaybackDisplayChecks.swift -o "$work/check"
"$work/check"
