# Moving gaze · 0.2 source preview

## Try a silent scene

Open [Silent.json](../Examples/Silent.json) with **Open Line**. In the inspector, expand **Gaze and posture** and choose **Try Demo**, or use **Load Targets** to select [Moving.targets.json](../Examples/Moving.targets.json). The first point moves right across the stage. At one second the character shifts attention to a second, higher point. At 1.8 seconds the targets disappear and the authored idle motion returns.

Drag the **Targets** lane to scrub. Labels show the available IDs, and gaps indicate no targets. Use **Pursuit speed** to change the tracking limit. **Save Style** stores the settings. A project also preserves the timeline. Save a separate project copy for 0.2 because older readers reject version 2. **Clear Targets** removes the timeline and its controller settings. Removing gaze and reaction data restores v1 project and track output when there are no [sentence intensity](EmotionArcs.md) settings.

From the repository root, replay the same silent fixture without opening the editor.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build/gaze
"$cli" bake Examples/Silent.json --targets Examples/Moving.targets.json --out build/gaze/demo.facetrack
"$cli" inspect build/gaze/demo.facetrack
"$cli" convert build/gaze/demo.facetrack --out build/gaze/demo.json
"$cli" convert build/gaze/demo.json --out build/gaze/replay.facetrack
cmp build/gaze/demo.facetrack build/gaze/replay.facetrack
```

To reapply saved settings, place `--style Performance.facestyle` before `--out`. Later seed or emotion options override the style.

## Controller

Swift's `GazeController` and the editor use the same caller-owned C99 state in [face.h](../Runtime/face.h). Create one per character. In C, call `face_gaze_init` with `face_gaze_defaults()`, then supply `face_set_targets` and `face_set_head_transform`. Call `face_gaze_step` with the elapsed seconds and a fresh 61-float base pose. An empty snapshot leaves that pose untouched. Check each return value for success. The live controller owns no heap memory. Offline playback caches gaze samples at 60 Hz to make scrubbing deterministic.

The controller chooses the highest positive salience, holds attention through a seeded dwell interval and occasionally glances at a different target. Salience raised to `salienceWeight` weights that choice. The default dwell is 0.65 s with ±15% jitter and a 12% glance probability. Zero salience suppresses a target. Removing the attended ID releases it immediately.

For an angular shift of A degrees, the cubic ease lasts T = `baseDuration` + 1.5 A / `peakSpeed`. Its maximum velocity is 1.5 A / T. The defaults are 32 ms and 650°/s. Pursuit is limited to 30°/s, with catch-up shifts beyond 4°. The head starts to follow after 80 ms when the offset exceeds 20°. Each eye stays within a 35° cone. Lid channels follow vertical gaze and preserve stronger blinks.

One stationary forward cue at least 1 m away, starting at zero with no head transform, preserves the original idle poses during timeline replay. Supply an explicit identity transform for true fixation. The live controller always computes fixation. A cue closer than 1 m triggers binocular convergence even without a transform. A point directly behind the head can remain outside the combined head and eye range.

## File contracts

The world is right-handed in metres, with +Y up, +Z forward and +X toward the character's anatomical left. Head translation is the midpoint of the eyes. Head-to-world rotation applies X, then Y, then Z, in radians. Left and right eyes sit at local X = +0.032 m and −0.032 m. Output gaze vectors are in head space.

A target timeline is a JSON array of snapshots ordered by strictly increasing `time` in seconds. Each replaces all prior targets and contains up to eight positive integer IDs, each with `position`, `velocity` (metres per second) and `salience` in 0…1. Positions and velocities are XYZ arrays. An optional `head` has XYZ arrays `position` and `rotation`, defaulting to the identity transform. Positions advance linearly until the next snapshot. Send a snapshot per frame to describe arbitrary head movement. An empty target list releases attention.

Times must stay within 0…600 seconds, with at most 36,001 snapshots. IDs must be unique per snapshot. Position components are bounded to ±1,000,000 m, velocity to ±10,000 m/s and rotation to ±π. Snapshots after the end of a line have no effect on the pose.

Version 2 project files add optional gaze targets and settings alongside the [reaction fields](Reactions.md). Version 2 style files include gaze or reaction settings. The style never contains host targets or event times.

FTRK v2 preserves the 32-byte v1 header and 61 little-endian Float32 values per sample. The low 16 bits at offset 4 contain version 2. The UInt32 at byte 20 gives a metadata length of exactly 12 bytes. Three UInt32 words follow the header for gazeTargets (0 or 1), the [reaction mask](Reactions.md) and the reserved emotion arc (0). The first sample starts at byte 44. Unknown lengths or flags are rejected. Track JSON adds `"gazeTargets": true` when targets are present. Tracks without gaze, reactions or sentence intensity retain v1 with a zero metadata length. All three versions play through `face_open` and `face_eval`.

## Synthetic checks

Run `swift test -j 3`. The [gaze tests](../Tests/KitTests/GazeTests.swift) use silent inputs. On the development Mac, worst horizontal gaze error after 300 ms was 0.00019° for a 20°/s target and 0.00019° with a stationary target and sinusoidal ±20° head yaw at 1 Hz. These measurements use the binocular mean at 10 m and a 60 Hz update. Across 2…30° shifts the maximum peak-speed discrepancy was 0.050% when sampling the live controller at 1 kHz. A 60 Hz baked track can miss the instantaneous peak.

The tests also cover convergence, lid movement, the head threshold, targets behind the head, disappearance, seeded dwell and glances, malformed metadata, C playback and JSON round trips. The example produced 121 identical frames across the SwiftPM and native Xcode CLI builds. These checks establish the numerical behavior of the synthetic scenes. Perceptual quality on character rigs still needs review.
