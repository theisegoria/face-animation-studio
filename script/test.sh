#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swift test -j 3
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
example="$PWD/Examples/Sample.faceproject"
work="$(mktemp -d "$PWD/build/check.XXXXXXXX")"
"$cli" demo --out "$work/Sample.faceproject"
cmp "$example" "$work/Sample.faceproject"
"$cli" inspect "$example"
"$cli" preview "$example"
"$cli" export "$example" --out "$work/Baked.facetrack"
test -s "$work/Baked.facetrack" || test -d "$work/Baked.facetrack"
./script/build_and_run.sh --build
app="$PWD/build/Build/Products/Debug/Face Animation Studio.app"
# Direct the copied document to this build, including when another build owns the file type.
open -n -g -a "$app" --env "STUDIO_SMOKE_RESULT=$work/render.txt" "$work/Sample.faceproject"
for ((i=0;i<120;i++)); do
    if test -s "$work/render.txt"; then
        cat "$work/render.txt"
        grep -q 'Sample: Metal frame completed' "$work/render.txt"
        exit 0
    fi
    sleep 0.5
done
echo 'No Metal frame received from the sample document.' >&2
exit 1
