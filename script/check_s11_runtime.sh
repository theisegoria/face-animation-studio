#!/bin/bash
# Compare the portable reader with four native GLB exports. CPU-only, using
# the licensed S-11 file already present in this checkout or installed payload.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
if [[ -n "${FACE_CLI:-}" ]]; then
    cli="$FACE_CLI"
elif [[ -x "$root/Command Line/face-animation" ]]; then
    cli="$root/Command Line/face-animation"
elif [[ -x "$root/Face Animation Studio.app/Contents/MacOS/face-animation" ]]; then
    cli="$root/Face Animation Studio.app/Contents/MacOS/face-animation"
elif [[ -f "$root/Package.swift" ]]; then
    swift build -c release -j 3 --product face-animation
    cli="$(swift build -c release --show-bin-path)/face-animation"
else
    printf 'Set FACE_CLI to the path of the face-animation executable.\n' >&2
    exit 2
fi
[[ -f "$cli" && -x "$cli" ]] || { printf 'Cannot run face-animation at %s\n' "$cli" >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/face-profile.XXXXXXXX")"
cleanup() {
    if [[ "$work" == */face-profile.???????? && -d "$work" ]]; then rm -rf -- "$work"; fi
}
trap cleanup EXIT
rig=Examples/S11.glb
profile="$work/S11.facefit"
track="$work/Fear.facetrack"
"$cli" contact-profile "$rig" --out "$profile"
"$cli" bake Examples/Prosody.speech-info.json --emotion fear --seed 42 --out "$track"
cp "$track" "$work/source.facetrack"
for i in 0 1 2 3; do
    lips=source; blinks=source
    if ((i & 1)); then lips=fitted; fi
    if ((i & 2)); then blinks=fitted; fi
    "$cli" convert "$track" --rig "$rig" --lip-contact "$lips" --blink-contact "$blinks" --out "$work/mode-$i.glb"
done
swift Tests/Runtime/S11Weights.swift "$rig" "$work"
flags=(-O3 -Wall -Wextra -Werror -Wpedantic -IRuntime -IExamples)
for file in face face_s11; do
    clang -std=c99 "${flags[@]}" -c "Runtime/$file.c" -o "$work/$file.o"
done
objects=("$work/face.o" "$work/face_s11.o")
clang -std=c99 "${flags[@]}" Tests/Runtime/s11.c "${objects[@]}" -lm -o "$work/check-c"
clang++ -std=c++17 "${flags[@]}" -x c++ Tests/Runtime/s11.c -x none "${objects[@]}" -lm -o "$work/check-cpp"
for host in check-c check-cpp; do
    printf '%s\n' "$host"
    "$work/$host" "$rig" "$profile" "$track" "$work/targets.txt" "$work/expected.bin"
done
cmp "$track" "$work/source.facetrack"
