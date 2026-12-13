# Live Face

This C99 example plays one named face track on a simulated 60 Hz frame clock. It consumes [Studio Link](../../docs/STUDIOLINK.md) tickets from a private folder and samples all 61 channels through [the face runtime](../../Runtime/face.h). It prints two weights, jaw opening and left smile, on each decision and once per second. It requires neither a window nor a network connection.

## Try two takes

From the repository root, build the host and the Swift command-line sender. The same C command works from a release folder containing `Runtime` and `Examples`. In a release folder set `cli="$PWD/Command Line/face-animation"` and skip the two Swift commands.

```sh
mkdir -p build
cc -std=c99 -Wall -Wextra -IRuntime Examples/LiveFace/host.c Runtime/face.c -lm -o build/live-face
swift build -j 2 --product face-animation
cli="$(swift build --show-bin-path)/face-animation"
export STUDIO_LINK_ROOT="$(mktemp -d "$PWD/build/live-demo.XXXXXXXX")"
"$cli" bake Examples/Silent.json --emotion happy --seed 17 --out "$STUDIO_LINK_ROOT/first.facetrack"
"$cli" bake Examples/Closures.speech-info.json --emotion sad --seed 23 \
    --arc-text Examples/Arc.txt --arc-language en --out "$STUDIO_LINK_ROOT/arc.facetrack"
"$cli" link send "$STUDIO_LINK_ROOT/first.facetrack" --channel scene --id dialogue
build/live-face "$STUDIO_LINK_ROOT/scene" dialogue --frames 120 &
host_pid=$!
sleep 0.5
"$cli" link send "$STUDIO_LINK_ROOT/arc.facetrack" --channel scene --id dialogue
wait "$host_pid"
"$cli" link status --channel scene --seq 1
"$cli" link status --channel scene --seq 2
```

The new folder starts at sequence 1. Both updates should report `applied`. The second swap restarts playback at age zero and changes the seed from 17 to 23. Omit `--frames` to keep listening. Playback holds the final pose until another accepted update arrives. To use the editor's default root, pass the actual channel folder under `~/Library/Application Support/StudioLink` and the exact asset ID published by the sender.

## How the host swaps a track

1. Open an existing private channel with `sl_open`. Use a dedicated channel and one consumer. This example rejects tickets for every ID except the command-line selection.
2. Poll once per frame. Studio Link checks ticket structure, size and CRC. A transport rejection already has an acknowledgement. A ready ticket still needs host validation.
3. For a presentation `facetrack`, copy bytes from the borrowed `sl_asset_fd` into the inactive slot. Check the ticket version against FTRK, validate the whole track with `face_open` and evaluate an initial pose. The header supports v1, v2 and v3. A style ticket cannot replace a playable track.
4. At the next frame boundary, swap slots and restart the playhead only for a valid candidate. Call `sl_ack` after the decision. The library closes its descriptor. The host keeps the selected bytes alive because `face_track` borrows them.
5. Call `face_eval` on every frame. A rejected update preserves the previous sequence and advances its playhead normally. A restarted process skips acknowledged tickets and begins with no active asset.

The example allocates two buffers at startup, about 16.8 MiB total for the maximum ten-minute tracks. It runs validation, file I/O and acknowledgements on one thread. Large transfers or slow storage can delay a frame. For a game with strict deadlines, prepare incoming tracks off the render thread and transfer ownership at its safe swap point. Only use this development channel with trusted same-account senders.

## Regression test

Run `./script/test_live_face.sh` from the repository, optionally passing an explicit path to the local CLI. It uses the existing Xcode CLI when available and otherwise builds in a temporary SwiftPM scratch directory under `build`. Python 3 injects faults into an isolated queue and compares sampled poses with the original track bytes. The test covers all three FTRK versions, unknown IDs, corrupt tracks with correct checksums, wrong and unsupported versions, CRC failure, a different asset kind, recovery and a receiver restart.
