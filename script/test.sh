#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
./script/check_playback.sh
swift test -j 3
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
version="$(awk -F '"' '/public static let version = /{print $2}' Sources/Kit/Studio.swift)"
test "$("$cli" --version)" = "face-animation $version"
example="$PWD/Examples/Sample.faceproject"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
"$cli" demo --out "$work/Sample.faceproject"
cmp "$example" "$work/Sample.faceproject"
bash script/check_project_exports.sh "$cli"
"$cli" inspect "$example"
./script/test_history.sh "$cli"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.facetrack"
test -s "$work/Baked.facetrack" || test -d "$work/Baked.facetrack"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/Debug/Face Animation Studio.app"
bash script/check_project_exports.sh "$app/Contents/MacOS/face-animation"
# Direct the copied document to this build, including when another build owns the file type.
# Compare the independent SwiftPM and Xcode products before launching the app.
"$cli" inspect "$example" > "$work/swiftpm.json"
"$app/Contents/MacOS/face-animation" inspect "$example" > "$work/xcode.json"
cmp "$work/swiftpm.json" "$work/xcode.json"
open -n -g -a "$app" --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$work/Sample.faceproject"
for ((i=0;i<180;i++)); do
    if test -s "$work/render.txt" && test -s "$work/render.txt.pid"; then
        pid="$(cat "$work/render.txt.pid")"
        if ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/render.txt"
            grep -q 'Sample: Metal frame completed' "$work/render.txt"
            echo 'Verified test application exit.'
            exit 0
        fi
    fi
    sleep 0.5
done
echo 'Sample rendering or application shutdown timed out.' >&2
exit 1
