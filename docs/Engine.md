# Speech timing, expression and playback

Face Animation Studio turns existing speech timings into a 60 Hz facial performance. The included [closure fixture](../Examples/Closures.speech-info.json) alternates bilabial and labiodental contacts with vowels and a pause. Import it, scrub the mouth contacts, then try different expressions and seeds. The procedural mask makes an external character asset optional.

In the app, choose **Speech → Embed Spoken WAV** to analyse and store the matching spoken line in the document. The WAV must be mono, 24 kHz and 16-bit PCM, with a duration within 40 ms of the timing data. Press Space to play. During audible playback, the mask follows the audio player's current time. The **Mute Preview** setting preserves the analysed expression while switching to the silent clock. Scrub or press Space to pause. Importing another timing file clears the old speech attachment.

Save the document to keep the source WAV and analysis. **Remove Speech** removes both from the document before sharing. The **Export** menu writes a face track, animated glTF, CSV table or JSON track. None of these exports embeds the source audio.

## Edit a performance

The default schematic uses live jaw, lip, eye and brow values. Choose **3D Mask** to inspect the procedural mesh and rotate it by dragging. **All** opens the 52-channel meter sheet. The phoneme, audio and curve lanes use the same playhead. Stress is marked on the phoneme boxes, and pauses leave gaps. Use the left and right arrows with the timeline focused to step one frame.

Choose **Morph Rig → Open Morph Rig…** to inspect a [local glTF or GLB](Rigs.md) against the same playhead. The rig stays in the current window. Use **Export → Animated Rig…** to preserve the selected mesh and append a clip.

Open **Pose tables** in the inspector to adjust individual channel weights for a viseme. Closure constraints still apply. **Save Style** writes `.facestyle` JSON with the language label, expression and behavior controls, and edited viseme weights. Reusing the style leaves the new line and any embedded speech intact. The language setting records the voice language for the style. Both languages use the same timed viseme vocabulary.

English and Japanese interface resources are included. The Japanese catalog entries await language review. The timing regression covers all 1,801 samples of a simulated 30-second audio clock. Actual device latency and display scheduling require a live playback check.

## Bake and convert

```sh
swift build
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build
"$cli" bake Examples/Closures.speech-info.json --emotion happy --seed 77 --out build/Line.facetrack
"$cli" inspect build/Line.facetrack
"$cli" convert build/Line.facetrack --out build/Line.json
"$cli" convert build/Line.facetrack --out build/Line.csv
"$cli" convert build/Line.facetrack --out build/Line.gltf
"$cli" convert build/Line.json --out build/Copy.facetrack
cmp build/Line.facetrack build/Copy.facetrack
```

The CLI accepts a complete NPCVoice `speech-info.json` payload. The editor saves imported bytes in the document so they travel with it. For the optional `--audio` argument, supply the matching spoken line as a 24 kHz signed PCM16 mono WAV. Audio contributes energy and pitch features only. The tool neither synthesizes speech nor infers timing from a recording.

| Field | Meaning |
| --- | --- |
| `duration` | Total seconds, 0.001–600 |
| `visemes[]` | `viseme`, `start`, `end` and `weight` from 0 to 1. Tokens are `sil PP FF TH DD kk CH SS RR aa E ih oh ou Y`. |
| `phonemeTrack[]` | `phoneme`, `start`, `end`, `stress` and `source`. All segments use seconds from the beginning of the line. |
| `emotion` | Optional local extension. The CLI uses this when `--emotion` is absent, otherwise defaults to neutral. The editor uses its own expression controls. |
| `prosody[]` | Optional local extension for precomputed features. Each 20 ms entry has normalized `energy` and `pitchHz`. |

Input lanes are ordered and non-overlapping. Empty lanes support an idle performance. Additional NPCVoice metadata is ignored. This tool accepts timed English or Japanese speech through the same viseme vocabulary. Audio alignment and language-specific transcription belong upstream.

## Animation model

The twelve expressions in index order are neutral, happy, sad, angry, fear, surprise, disgust, contempt, pain, exertion, concentration and fatigue. Jaw and lip controls scale independently. A seed in 0–65,535 determines blink timing, gaze targets and idle phase.

1. Apply a slow idle phase and the expression layer. Merge [reaction cues](Reactions.md) by per-channel maximum. Schedule 150 ms base blinks near pauses where possible. Sustained fear accelerates the idle blink and glance clocks.
2. Add upper-face movement from lexical stress. With supplied speech, estimate loudness and YIN-style pitch over 40 ms windows at a 20 ms hop.
3. Blend visemes with asymmetric exponential dominance. A segment can influence the preceding and following 120 ms. Neighboring targets soften transitions.
4. Force closure on P/B/M and F/V contacts, including matching PP and FF visemes. Clamp the 52 weights to 0–1. Labiodental contacts additionally roll the lower lip.
5. Emit intrinsic head angles and two normalized forward gaze vectors. The stage displays these through a stylized mask. The channel sheet lists all 52 weights in track order.

## Live NPCVoice timing

Use `FaceStream` in Swift or send newline-delimited JSON to the CLI.

```sh
"$cli" stream Examples/Closures.chunks.jsonl --emotion happy --seed 77
"$cli" stream - --emotion happy --seed 77 < Examples/Closures.chunks.jsonl
```

Each line is an envelope like `{"through":0.16,"final":false,"info":{"phonemes":"","gainDB":0,"visemes":[],"phonemeTrack":[]}}`. The `info` object holds one NPCVoice speech-chunk-info payload. `through` gives the time in seconds up to which all segment data has arrived, including any trailing silence. Each segment appears once, in order, using absolute line times. Set `final` on the last chunk to flush remaining frames.

```swift
var stream = FaceStream(project: project)
let frames = try stream.append(info: chunkData, through: audioEndSeconds, final: isLast)
```

Each append returns stable 60 Hz frames with `seconds` and 61 `values` in `FaceStream.channels` order. Each CLI reply is one JSON array, possibly empty. The caller buffers speech by 120 ms plus its processing and delivery margin. The stream retains the current line's timing history and uses lexical stress for prosody. The offline baker can additionally analyse a speech WAV. The compact C reader samples precomputed tracks.

The test suite compares streamed and offline poses sample for sample on the closure fixture and rejects late or overlapping chunk data.

## Output formats

- The compact `.facetrack` is little-endian. Its 32-byte header and optional [v2 gaze metadata](Gaze.md) or [v3 sentence arcs](EmotionArcs.md) precede 61 binary32 values per frame. The first 52 are ARKit-named channels in the exact order in the [JSON schema](track.schema.json), then head X/Y/Z radians, left gaze X/Y/Z and right gaze X/Y/Z. +Y is up and +Z is forward. The reference mask applies X, then Y, then Z.
- JSON stores the same metadata and samples. Converting a generated track through JSON preserves its bytes. CSV supplies seconds and all 61 named columns.
- glTF 2.0 embeds the procedural mask, 52 linear morph targets, timed weight animation and quaternion head rotation. Target names are in `mesh.extras.targetNames`. Gaze motion is conveyed by the eye-look weights. Use FTRK or JSON for the explicit unit vectors. Linear morph addition can differ slightly from the procedural mask where controls interact.
- The optional `--rig` argument to `bake` and `convert` writes those channels in the supplied rig’s target order. The [rig guide](Rigs.md) describes its supported geometry and matching C runtime binding.

| Offset | Type | Meaning |
| ---: | --- | --- |
| 0 | 4 ASCII bytes | `FTRK` |
| 4 | uint16 | Version 1, 2 or 3 |
| 6 | uint16 | 61 floats per frame |
| 8 | uint32 | 60 frames/s |
| 12 | uint32 | `1 + ceil(durationMicroseconds × 60 / 1,000,000)` |
| 16 | uint32 | Duration in microseconds |
| 20 | uint32 | Metadata bytes after header, 0 for v1, 12 for v2 or 12 + 16 bytes per sentence for v3 |
| 24 | uint32 | Seed |
| 28 | uint32 | Expression index |

The last sample sits at the exact line end, even for a fractional final frame. The reader checks length, version, reserved fields, finite values, coefficient bounds and gaze norms before accepting a track.

## Engine integration

Compile [face.c](../Runtime/face.c) as C99, linking the math library where required. Include [face.h](../Runtime/face.h) from C or C++. Open a track once, keep the backing bytes alive, then evaluate by playback time.

```c
#include "face.h"

int sample_line(const void *bytes, size_t size, double seconds, float pose[FACE_FLOATS]) {
    face_track track;
    if (!face_open(&track, bytes, size)) return 0;
    return face_eval(&track, seconds, pose);
}
```

The hot path performs no allocation. It linearly interpolates channel values and renormalizes gaze. It clamps finite timestamps to the line and rejects invalid timestamps. Use `swift test` to check contacts, all twelve expressions, deterministic playback, end-of-line interpolation, malformed files and morph topology.
