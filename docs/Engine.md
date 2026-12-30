# Speech timing, expression and playback

Face Animation Studio turns existing speech timings into a 60 Hz facial performance. The included [closure fixture](../Examples/Closures.speech-info.json) alternates bilabial and labiodental contacts with vowels and a pause. Import it, scrub the mouth contacts, then try different expressions and seeds. The procedural mask makes an external character asset optional.

In the app, choose **More → Speech → Embed Spoken WAV** to analyse and store the matching spoken line in the document. The WAV must be mono, 24 kHz and 16-bit PCM, with a duration within 40 ms of the timing data. Press Space to play. During audible playback, the mask follows the audio player's current time. The **Mute Preview** setting preserves the analysed expression while switching to the silent clock. Scrub or press Space to pause. Importing another timing file clears the old speech attachment.

Save the document to keep the source WAV and analysis. **Remove Speech** removes both from the document before sharing. The **Export** menu writes a face track, animated glTF or GLB, CSV table or JSON track. None of these exports embeds the source audio.

For face tracks, mask animations, CSV and JSON, the editor and the `export` command check new and existing destinations against the project's current, undo and redo links. Choose a separate file outside linked folders and capture bundles. Missing assets still reserve their names in their own folders, including after **Save As**. If the destination changes during rendering, choose it again after reviewing the change.

## Edit a performance

The default schematic uses live jaw, lip, eye and brow values. Choose **3D Mask** to inspect the procedural mesh and rotate it by dragging. **All** opens the 52-channel meter sheet. The phoneme, audio and curve lanes use the same playhead. Stress is marked on the phoneme boxes, and pauses leave gaps.

Focus the speech timeline or playback slider and use the left and right arrows to visit the previous or next exported frame. After scrubbing between frames, each arrow lands on the first key in that direction. Stepping back from the end visits the last full 60 Hz key even when the final interval is very short. VoiceOver adjustments follow the same keys and report the zero-based frame number.

The schematic, channel meters and 3D mask show the exported pose at each key. Between keys they blend the two poses and normalize the gaze directions. The viseme label follows the source timing, so a lip closure can begin blending just before the label changes. A target released on the last key stays active on the preceding frame.

The jaw, funnel and blink graphs sample that same animation at up to 360 evenly spaced points. Use frame stepping to inspect details between plotted points on longer takes.

Choose **More → Morph Rig → Open Morph Rig…** to inspect a [local glTF or GLB](Rigs.md) against the same playhead. The rig stays in the current window. Use **More → Animated Rig (glTF)…** or **Animated Rig (GLB)…** to preserve the selected mesh and append a clip. The `bake` and `convert` commands also accept either `.gltf` or `.glb` with or without a rig.

Open **Pose tables** in the inspector to adjust individual channel weights for a viseme. Closure constraints still apply. **Save Style** writes `.facestyle` JSON with the language label, expression and behavior controls, and edited viseme weights. Reusing the style leaves the new line and any embedded speech intact. The language setting records the voice language for the style. Both languages use the same timed viseme vocabulary.

English and Japanese interface resources are included. The Japanese catalog entries await language review.

### Playback timing

The editor and capture viewer read an absolute player timestamp on display refresh. A coalescing timer supplies samples between refreshes or when a display stops sending callbacks. Muted playback uses elapsed time. Each playback request clamps progress to the selected range and to the previous position. This prevents a backward jump when a newly started player reports a timestamp just before the seek point. Scrubbing starts a new request and resets that bound.

`./script/check_playback.sh` exercises cancellation, restart, range ends, a missing display and a recorded backward timestamp sequence. It opens no windows and uses no audio device. The package tests separately cover 1,801 samples of a simulated 30-second clock.

A 30-second silent playback trial on one Mac used a 48 kHz output device, a 60 Hz display and the production pose evaluator. An independent display callback compared the stored pose time with the player position. With the earlier polling loop the worst gap was 28.04 ms, with 12 gaps over 16.67 ms. The new driver measured 9.50 ms worst and no gaps over 16.67 ms across 1,800 advancing-clock observations. Median delay increased from 5.73 ms to 8.83 ms. A single trial on a shared machine cannot establish a timing guarantee. The test measured callback scheduling with no visible window. It did not measure rendered frame delivery, speaker latency or end-to-end lip sync.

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

Input lanes are ordered and non-overlapping. Empty lanes support an idle performance. Additional NPCVoice metadata is ignored. This tool accepts timed English or Japanese speech through the same viseme vocabulary. Audio alignment belongs upstream. For Japanese without upstream timing, `face-animation kana` builds a line from a [kana reading and a tempo](Kana.md).

## Animation model

The twelve expressions in index order are neutral, happy, sad, angry, fear, surprise, disgust, contempt, pain, exertion, concentration and fatigue. Jaw and lip controls scale independently. A seed in 0–65,535 determines blink timing, gaze targets and idle phase.

1. Apply a slow idle phase and the expression layer. Merge [reaction cues](Reactions.md) by per-channel maximum. Schedule 150 ms base blinks near pauses where possible. Sustained fear accelerates the idle blink and glance clocks. Pauses are mapped onto that faster clock before a blink is moved into one (changed on 13 December 2026: earlier builds compared the two clocks directly, so a line with sustained fear before a pause longer than 150 ms can now bake different blink channels; other lines are unchanged).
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

Each append returns stable 60 Hz frames with `seconds` and 61 `values` in `FaceStream.channels` order. Each CLI reply is one JSON array, possibly empty. By default the stream uses lexical stress. For precomputed audio features, include the **full line** of `prosody` in the first chunk's `info` object and omit it from later chunks. Each 20 ms entry uses `energy` in 0–1 and `pitchHz` in 0–1000. Supply at most 30,001 entries. Interpolation starts at line time zero and holds the last value at the end of a short track. Later replacements are rejected without consuming timing. `stream-profile` exercises this path whenever the speech-info file contains prosody.

### Replay the prosody example

[Prosody.speech-info.json](../Examples/Prosody.speech-info.json) and [Prosody.chunks.jsonl](../Examples/Prosody.chunks.jsonl) use the Closures timing with 79 synthetic speech measurements. The first chunk carries the full set. The example exercises changing emphasis, a pause and the last partial frame. It requires no audio device.

~~~sh
work=$(mktemp -d)
cli=.build/release/face-animation
style=Examples/Performance.facestyle
"$cli" bake Examples/Prosody.speech-info.json --emotion sad --seed 41 --style "$style" --out "$work/Line.facetrack"
"$cli" inspect "$work/Line.facetrack"
"$cli" stream Examples/Prosody.chunks.jsonl --style "$style" --emotion sad --seed 41 > "$work/Frames.jsonl"
"$cli" stream-profile Examples/Prosody.speech-info.json --chunk 0.03 --style "$style" --emotion sad --seed 41
~~~

The style provides defaults. Explicit `--seed` and `--emotion` now take precedence even when they appear before `--style`. Earlier builds could silently replace them with the style's values. Omit those flags to keep the saved settings. Supply each option once. With neither a style nor an explicit emotion, `bake` and `stream-profile` use the full line's emotion when present. A chunk stream starts neutral by default, so pass the same emotion explicitly when replaying a labelled line.

Expect a sad expression, seed 41, 96 samples and zero maximum difference from the offline bake. On the development Mac, file and standard-input replay matched across the Release CLI, the standalone Xcode CLI and the embedded app command. All 5,856 Float32 values matched the baked track in each build. The portable C99 evaluator differed by at most 0.00000012 at sample times. This checks metadata and pose evaluation. It does not measure a live speech provider's latency.

In Swift, pass the UTF-8 bytes of one full envelope to `try stream.append(envelope: data)` or use `append(info:through:final:)` with its separate fields. Both follow the same validation and timing rules. A malformed CLI row reports its one-based line number and the field path with zero-based array indices, for example `Line 2: Missing or invalid field info.prosody[0].energy.` A failed CLI invocation may already have written earlier rows. Fix the input and replay the complete line.

### Latency bound

A sample is released once timing has arrived for 120 ms beyond it (`FaceStream.lookAhead`). Three statements follow, and each is tested.

- After an append with end time `through`, every sample earlier than `through − 120 ms` has been returned. The newest returned sample therefore trails `through` by at most 136.7 ms, the look-ahead plus one 60 Hz interval (`FaceStream.latencyBound`). The bound is reached when a sample falls exactly on the look-ahead edge.
- A sample is returned by the first append whose `through` passes it by 120 ms. With chunks that cover at most C seconds, timing has arrived for at most 120 ms + C beyond a sample when it is released. The caller delays speech playback by 120 ms plus its own processing and delivery margin.
- Every returned sample equals the offline bake with the same style, seed, reactions, gaze targets and optional precomputed prosody. Later chunks never change a returned sample. Whole-sentence emotion analysis and extracting pitch from a WAV remain offline operations.

A chunk holds whole segments. Each segment starts at or after the previous `through` and ends by the new one, so a long pause arrives as one chunk and its samples are released together. A rejected chunk leaves the stream unchanged and a corrected chunk can follow. `stream.through` and `stream.newest` report the received end time and the newest returned sample.

Each append costs time in proportion to its new segments and samples. It no longer rebuilds the line received so far. The stream keeps the segments and the 60 Hz reaction and gaze overlays of the current line, at most 600 seconds.

### Profile a line

`stream-profile` cuts a complete line into chunks of whole segments, streams it and compares every sample with the offline bake. It fails when a sample differs or a bound is exceeded.

```sh
"$cli" stream-profile Examples/Closures.speech-info.json --chunk 0.05 --emotion happy --seed 77
```

`--chunk` is the target span in seconds, 0.1 by default. A cut moves to the next segment end when a segment would straddle it. The command accepts the same `--emotion`, `--seed`, `--targets`, `--reactions` and `--style` options as `stream`. Supply the [gaze timeline](Gaze.md#author-a-look) before the stream begins. `FaceStream.profile(line:project:chunk:)` returns the same figures in Swift.

### Local checks

The measurements below come from a MacBook Pro (Mac17,2, Apple M5) on macOS 27.2.1 while other builds were running. Timings are from a Release build and vary between runs.

- Six seeded lines of 150 random segments, with contacts as short as one frame and pauses of 60–600 ms, were streamed in single-segment, random and whole-line chunks under six setups: plain, edited poses with 55 blinks per minute, a reaction timeline with sustained fear, moving gaze targets with reactions, a first cue eight seconds into the line and release-only cues. All 133,200 samples over 6,414 appends equalled the offline bake. The largest hold-back was 136.662 ms.
- The closure fixture gave 96 equal samples in 8 chunks, held back by at most 133.3 ms. Its 360 ms pause is one segment, so 476.7 ms of timing had arrived beyond one sample against a bound of 480 ms.
- A 545.4 s kana line, 130 repetitions of [Kana.txt](../Examples/Kana.txt) at 150 ms per mora, was profiled with the reaction example in 20 ms chunks: 4,289 appends and 32,725 equal samples, held back by at most 134.2 ms. Across five runs the median append took 0.010–0.020 ms and the slowest 0.11–5.2 ms.
- On a two-minute seeded line the median cost per released sample was no higher in the last quarter than in the first (0.018 against 0.028 ms in a Debug test run). Before this change each append rebuilt the whole line: a ten-minute seeded line in 4,918 single-segment chunks with reactions took 65.7 s to stream in a Debug build at commit `5d46bf9` and 1.5 s afterwards. Without reactions the two builds wrote identical bytes in 7.0 s and 0.7 s.
- A kana line with the reaction demo streamed equal to its bake at chunk targets of 20 ms, 100 ms, 500 ms and one whole-line chunk. Chunks with an unknown viseme, a segment past the end time or malformed JSON were rejected and the stream then finished equal to the bake.

To repeat the long profile:

```sh
mkdir -p build/stream
for i in $(seq 130); do cat Examples/Kana.txt; done > build/stream/long.txt
"$cli" kana build/stream/long.txt --mora 0.15 --out build/stream/long.speech-info.json
"$cli" stream-profile build/stream/long.speech-info.json --chunk 0.02 --reactions Examples/Reactions.json
```

Processing time is the only measured delay. Audio device latency, display scheduling and delivery from the speech provider are outside these checks and need a live host.

## Output formats

- The compact `.facetrack` is little-endian. Its 32-byte header and optional [v2 gaze metadata](Gaze.md) or [v3 sentence arcs](EmotionArcs.md) precede 61 binary32 values per frame. The first 52 are ARKit-named channels in the exact order in the [JSON schema](track.schema.json), then head X/Y/Z radians, left gaze X/Y/Z and right gaze X/Y/Z. +Y is up and +Z is forward. The reference mask applies X, then Y, then Z.
- JSON stores the same metadata and samples. Converting a generated track through JSON preserves its bytes. CSV supplies seconds and all 61 named columns.
- glTF 2.0 embeds the procedural mask, 52 linear morph targets, timed weight animation and quaternion head rotation. Target names are in `mesh.extras.targetNames`. Gaze motion is conveyed by the eye-look weights. Use FTRK or JSON for the explicit unit vectors.
- Mask glTF and GLB exports scale squint, eye widening and vertical gaze with the opening of each eyelid. This keeps a blink combined with a squint from inverting the eye.
- Mouth closure reduces jaw travel and lip separation while retaining upper lip lift. This keeps an adjacent vowel from opening a PP or FF contact. When the jaw moves during partial closure, the mask uses its otherwise stationary `mouthClose` target to correct the lip gap halfway through closure. Wide eyes and lifted lips can extend individual targets, with their keys rescaled to stay within 0–1. Keep the animation with its exported mask mesh. Other interacting controls and motion between keys can still differ under linear morph addition. FTRK, JSON, CSV and custom rig exports retain their own channel values.
- The optional `--rig` argument to `bake` and `convert` writes those channels in the supplied rig’s target order. The [rig guide](Rigs.md) describes its supported geometry and matching C runtime binding.
- glTF and GLB store key times as 32-bit floats. If the final pose and the preceding 60 Hz sample round to the same time, the exporter keeps both poses and advances only the endpoint by one representable step. This prevents the last expression or head turn from starting a frame early. FTRK retains the exact duration in microseconds.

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
