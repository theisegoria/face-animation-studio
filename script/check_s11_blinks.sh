#!/bin/bash
# Render the real S-11 vertex buffers and portrait shaders without a visible window.
# Set FACE_BLINK_RESULTS to a new directory to retain matching eye crops.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
xcodebuild -project FaceAnimationStudio.xcodeproj -scheme FaceAnimationStudio \
    -destination 'platform=macOS,arch=arm64' -configuration Debug -derivedDataPath "$PWD/build" \
    -jobs 3 CODE_SIGNING_ALLOWED=NO build -quiet
products="$PWD/build/Build/Products/Debug"
work="$(mktemp -d "${TMPDIR:-/tmp}/face-blinks.XXXXXXXX")"
finish() {
    local result=$?
    trap - EXIT
    echo "Removing temporary blink probe and Metal library ($(du -sk "$work" | cut -f1) KiB)."
    rm -f -- "$work/probe" "$work/default.metallib" "$work/probe.profraw"
    rmdir -- "$work"
    exit "$result"
}
trap finish EXIT
cp "$products/Face Animation Studio.app/Contents/Resources/default.metallib" "$work/"
xcrun --sdk macosx swiftc -O -j 3 -parse-as-library -swift-version 6 -D DEBUG -profile-generate \
    -target arm64-apple-macosx27.0 -I "$products" -I Config -L "$products" \
    -lFaceAnimationStudioKit -lCompanionLink -lCompanionFormat -lc++ -lz \
    -module-alias StudioKit=FaceAnimationStudioKit \
    App/Viewport.swift App/RigMaterials.swift Tests/Runtime/S11Blinks.swift -o "$work/probe"
if [[ -n "${FACE_BLINK_RESULTS:-}" ]]; then mkdir "$FACE_BLINK_RESULTS"; fi
LLVM_PROFILE_FILE="$work/probe.profraw" "$work/probe"
