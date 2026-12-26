#!/bin/bash
# Headless exercise of the actual CLI entry point. Only use disposable inputs.
set -euo pipefail
cd "$(dirname "$0")/.."
cli="${1:?Supply the path to face-animation}"
work="$(mktemp -d "${TMPDIR:-/tmp}/face-export.XXXXXXXX")"
cleanup() {
    if [[ "$work" == */face-export.???????? && -d "$work" && ! -L "$work" ]]; then rm -rf -- "$work"; fi
}
trap cleanup EXIT
reject() {
    if "$cli" "$@" > "$work/rejected.log" 2>&1; then
        echo "Unexpected success for $1" >&2
        exit 1
    fi
}
source_file="$work/New.faceproject"
"$cli" demo --out "$source_file" >/dev/null
cmp Examples/Sample.faceproject "$source_file"
printf '\n' >> "$source_file"
cp "$source_file" "$work/expected"
reject demo --out "$source_file"
reject demo --out "$work/Other.json"
ln -s "$source_file" "$work/Alias.json"
ln "$source_file" "$work/Linked.glb"
ln -s "$work" "$work/Folder"
for target in "$source_file" "$work/Alias.json" "$work/Linked.glb" "$work/Folder/New.faceproject"; do
    reject export "$source_file" --out "$target"
    test "$source_file" -ef "$target"
    cmp "$work/expected" "$source_file"
done
project="$work/History.faceproject"
"$cli" history init "$source_file" --out "$project" >/dev/null
cp Examples/RigGrid.gltf "$work/Rig.gltf"
"$cli" history link "$project" --file "$work/Rig.gltf" --kind mesh --role rig >/dev/null
reject export "$project" --out "$work/Rig.gltf"
"$cli" history undo "$project" >/dev/null
reject export "$project" --out "$work/Rig.gltf"
"$cli" history redo "$project" >/dev/null
"$cli" history unlink "$project" --role rig >/dev/null
reject export "$project" --out "$work/Folder/Rig.gltf"
cmp Examples/RigGrid.gltf "$work/Rig.gltf"
mv "$work/Rig.gltf" "$work/Original.gltf"
reject export "$project" --out "$work/Folder/Rig.gltf"
test ! -e "$work/Rig.gltf"
"$cli" export "$project" --out "$work/Line.facetrack" >/dev/null
"$cli" inspect "$work/Line.facetrack" | grep -q 'FTRK'
for suffix in json csv gltf glb; do
    "$cli" export "$project" --out "$work/Line.$suffix" >/dev/null
    "$cli" convert "$work/Line.facetrack" --out "$work/Reference.$suffix" >/dev/null
    cmp "$work/Line.$suffix" "$work/Reference.$suffix"
done
echo 'Verified project safety, linked assets and all five face export formats.'
