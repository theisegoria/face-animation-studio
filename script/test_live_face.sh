#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mkdir -p build
work="$(mktemp -d "$PWD/build/live-face.XXXXXXXX")"
export STUDIO_LINK_ROOT="$work/channels"
mkdir "$STUDIO_LINK_ROOT"

# Optional first argument selects the CLI that will publish real local tickets.
cli="${1:-$PWD/build/Build/Products/Debug/face-animation}"
if [[ $# -eq 0 ]] && { [[ ! -x "$cli" ]] || ! "$cli" --help | grep -F 'link send ' >/dev/null; }; then
    swift build --scratch-path "$work/swift" -j 2 --product face-animation
    cli="$(swift build --scratch-path "$work/swift" --show-bin-path)/face-animation"
fi
cc -std=c99 -pedantic -Wall -Wextra -Werror -IRuntime Examples/LiveFace/host.c Runtime/face.c -lm -o "$work/live-face"
"$cli" bake Examples/Silent.json --emotion happy --seed 17 --out "$work/first.facetrack"
"$cli" bake Examples/Silent.json --emotion neutral --seed 29 --targets Examples/Moving.targets.json --out "$work/gaze.facetrack"
"$cli" bake Examples/Closures.speech-info.json --emotion sad --seed 23 --arc-text Examples/Arc.txt --arc-language en --out "$work/arc.facetrack"

send() {
    "$cli" link send "$work/$1.facetrack" --channel scene --id "$2" >> "$work/sent.jsonl"
}
send first dialogue
send arc other
send first dialogue
send arc dialogue
send first dialogue
send first dialogue
send gaze dialogue
send first dialogue
send arc dialogue
channel="$STUDIO_LINK_ROOT/scene"

# Fault injection is confined to this fresh private queue, before the host opens
# it. In particular, ticket 3 passes the transport checksum and fails face_open.
python3 - "$channel" <<'PY'
import json, pathlib, struct, sys, zlib
folder = pathlib.Path(sys.argv[1])
for seq in (3, 4, 5, 6, 8):
    path = folder / f"ticket-{seq}.json"
    t = json.loads(path.read_bytes())
    asset = folder / t["path"]
    if seq == 3:
        data = bytearray(asset.read_bytes())
        struct.pack_into("<I", data, 8, 59)
        asset.write_bytes(data)
        t["crc32"] = zlib.crc32(data)
    elif seq == 4:
        t["formatVersion"] = 2  # valid ticket version, incorrect for these bytes
    elif seq == 5:
        t["formatVersion"] = 4
    elif seq == 6:
        t["crc32"] ^= 1
    else:
        # A supported presentation asset that does not belong in a track slot.
        data = b'{"version":1}'
        t.update(assetKind="facestyle", path="asset-8.facestyle", bytes=len(data), crc32=zlib.crc32(data))
        (folder / t["path"]).write_bytes(data)
        head = folder / "head"
        head.write_bytes(head.read_bytes().replace(b"8 facetrack dialogue\n", b"8 facestyle dialogue\n"))
    path.write_text(json.dumps(t, sort_keys=True, separators=(",", ":")))
PY

"$work/live-face" "$channel" dialogue --frames 12 | tee "$work/frames.txt"
for seq in {1..9}; do
    "$cli" link status --channel scene --seq "$seq" >> "$work/status.jsonl"
done
# A new consumer skips acknowledged tickets and never replays a stale track.
"$work/live-face" "$channel" dialogue --frames 1 > "$work/restart.txt"
python3 - "$work" <<'PY'
import json, math, pathlib, struct, sys
work = pathlib.Path(sys.argv[1])
rows = [dict(item.split("=", 1) for item in line.split()) for line in (work/"frames.txt").read_text().splitlines()]
acks = [json.loads(line) for line in (work/"status.jsonl").read_text().splitlines()]
assert len(acks) == 9 and len(rows) == 10
accepted = {1:("first", 1, 17), 7:("gaze", 2, 29), 9:("arc", 3, 23)}
reasons = {2:"unknown asset ID", 3:"invalid FTRK data", 4:"track version mismatch",
           5:"unsupported formatVersion", 6:"CRC32 mismatch", 8:"expected a presentation facetrack"}
active = 0
for seq, ack in enumerate(acks, 1):
    expected = "applied" if seq in accepted else "rejected"
    assert ack["seq"] == seq and ack["status"] == expected, ack
    if seq in reasons:
        assert reasons[seq] in ack["message"], ack
    row = rows[seq-1]
    assert row["event"] == expected and int(row["seq"]) == seq and int(row["frame"]) == seq-1, row
for row in rows:
    if row["event"] == "applied":
        active = int(row["seq"])
    name, version, seed = accepted[active]
    age = int(row["frame"])-(active-1)
    assert [int(row[x]) for x in ("active","age","version","seed")] == [active,age,version,seed], row
    # Independent FTRK sample lookup at exact 60 Hz frame boundaries.
    data = (work/(name+".facetrack")).read_bytes()
    start = 32+struct.unpack_from("<I", data, 20)[0]+age*61*4
    for channel, key in ((24,"jawOpen"), (43,"smileLeft")):
        value = struct.unpack_from("<f", data, start+channel*4)[0]
        assert math.isclose(float(row[key]), value, abs_tol=1e-6), (row,key,value)
assert rows[-1]["frame"] == "11" and rows[-1]["event"] == "idle"
assert "event=idle seq=0 active=0" in (work/"restart.txt").read_text()
print("Live Face passed. Three track swaps, six rejections, uninterrupted playback, recovery and no replay.")
PY
