# The `.facecapture` bundle

A `.facecapture` is one take recorded by Face Capture on an iPhone: the face coefficients, head pose and eye
transforms ARKit reported while a line was read, with the audio. Face Animation Studio imports it as a 61-channel
track and as a reference to compare a procedural bake against.

The code that reads, writes and validates this format is the `CompanionFormat` target
([FaceCapture.swift](../Sources/CompanionFormat/FaceCapture.swift),
[FaceFrame.swift](../Sources/CompanionFormat/FaceFrame.swift),
[CaptureManifest.swift](../Sources/CompanionFormat/CaptureManifest.swift)). It builds for macOS 27 and iOS 27 and is
the same code on the phone and the Mac.

A capture holds a recording of a person's face and voice. Treat it as personal data. `captures/` is ignored by Git in
this repository.

## Layout

A directory with the extension `facecapture` and the type identifier `io.github.theisegoria.facecapture`, which
conforms to `com.apple.package`. The iPhone app exports the type and the Mac app imports it.

```
Line.facecapture/
  manifest.json     required
  frames.bin        required
  audio.wav         when the take has audio
  speech24k.wav     when the take has audio
  words.json        when word recognition ran
```

The whole bundle is at most 1 GiB.

## `manifest.json`

UTF-8 JSON. The writer sorts keys and pretty-prints, so the same capture always gives the same bytes.

| Field | Type | Meaning |
|---|---|---|
| `format` | string | `io.github.theisegoria.facecapture` |
| `formatVersion` | int | 1 |
| `captureId` | UUID string | unique per capture |
| `createdAt` | RFC 3339 string | device clock, UTC |
| `app` | `{name, version, build}` | the app that wrote the capture |
| `device` | `{model, systemVersion, capabilities[]}` | `model` is the model identifier, such as `iPhone17,1`. `capabilities` lists `truedepth` and `lidar` when the phone has them |
| `clock` | `{source, unit, audio?}` | `source` is `ARFrame.timestamp` for a live take and `unit` is `s`. `audio` names the path that delivered the audio: `ARSession.audioSampleBuffer`, or `AVAudioEngine.hostTime` when the fallback was used |
| `files` | array of `{path, role, bytes, sha256}` | every payload file. Hashes are lowercase hex |
| `notes` | string, optional | free text |
| `studio` | object | below |

Roles are `frames`, `audio`, `speech` and `words`.

### `studio`

```json
"studio": {
  "prompt": {"text": "Hold the door.", "language": "en", "emotion": "neutral", "scriptLine": 12},
  "frameCount": 371, "durationSeconds": 6.1667,
  "neutral": {"start": 0.0, "end": 1.5},
  "videoFormat": {"fps": 60, "width": 1280, "height": 720},
  "audio": {"sampleRate": 48000, "channels": 1, "firstSampleTime": 1234.567},
  "blendShapeNames": ["browDownLeft", "...", "tongueOut"],
  "take": 1, "droppedFrames": 0
}
```

- `prompt.language` is `en` or `ja`. `prompt.emotion` is optional and, when present, one of the studio's 12 names:
  neutral, happy, sad, angry, fear, surprise, disgust, contempt, pain, exertion, concentration, fatigue.
  `prompt.scriptLine` is the 1-based line number in the phone's script.
- `durationSeconds` is the last frame's timestamp minus the first frame's.
- `neutral` is the window, in seconds from the first frame, in which the reader looked at the lens with a relaxed
  face. The importer takes the head's rest pose from it.
- `videoFormat` is the camera format ARKit ran. `fps` is the nominal rate; the timestamps in `frames.bin` are the
  truth.
- `audio` is present exactly when `audio.wav` is. `firstSampleTime` is the capture-clock time of its first sample.
- `blendShapeNames` is the 52 ARKit names in the order the coefficients are stored. Version 1 requires the studio's
  own order (alphabetical, `browDownLeft` first, `tongueOut` last).
- `take` counts takes of the same script line from 1. `droppedFrames` counts frames the phone could not write in
  time. Both are optional.

## `frames.bin`

Little-endian. A 16-byte header, then one 424-byte record per frame.

| Offset | Type | Value |
|---|---|---|
| 0 | 4 bytes | `FCAP` |
| 4 | uint32 | version, 1 |
| 8 | uint32 | frame count |
| 12 | uint32 | floats per frame, 103 |

Each record:

| Offset | Type | Value |
|---|---|---|
| 0 | float64 | timestamp in seconds on the clock named in `clock.source` |
| 8 | uint32 | flags. Bit 0: the face is tracked. Bit 1: camera tracking is normal |
| 12 | 52 × float32 | coefficients, 0 to 1, in `blendShapeNames` order |
| 220 | 16 × float32 | head transform, column-major (`ARFaceAnchor.transform`) |
| 284 | 16 × float32 | left eye transform, column-major, in face space |
| 348 | 16 × float32 | right eye transform, column-major, in face space |
| 412 | 3 × float32 | `lookAtPoint`, in face space |

The brief for this format gave the float count as 89. The fields it lists add up to 103
(52 + 16 + 16 + 16 + 3), and 103 is what the file holds.

A frame in which no face was found is still written, with bit 0 clear and the last tracked values repeated, so the
timeline has no holes.

`face-animation capture-dump <bundle> [--frames N]` prints the manifest summary and the first N frames as text.

## Audio

- `audio.wav`: mono 16-bit PCM at the device's rate, usually 48 kHz, with the canonical 44-byte header. The recorder
  rounds each callback's start to the nearest sample relative to `firstSampleTime`. It skips already recorded
  samples and fills gaps as short as one sample with silence in blocks of at most 64 KiB. Sample *n* stays at
  `firstSampleTime + n / sampleRate`. The recorder ignores an individual clock jump larger than ten minutes
  or a callback that would exceed the capture byte limit. Later valid audio can still be recorded.
- `speech24k.wav`: mono 24 kHz 16-bit PCM. Sample zero is the first face frame. For a take within the studio's
  ten-minute limit, the file contains the frame span rounded to the nearest 24 kHz sample. Face Capture trims
  microphone preroll and overrun, resamples the overlap with a Hann-windowed sinc and fills missing time at either
  end with silence. For example, if the fallback microphone starts 1.25 seconds after the first frame, its first
  sample lands at index 30,000. Recognition and Mac playback share that timeline. The original `audio.wav` and
  its `firstSampleTime` stay intact for phone review. Earlier captures may have a shorter speech copy and early
  word timings when the microphone started late. Opening an existing bundle leaves its files unchanged.

## `words.json`

```json
[{"word": "Hold", "start": 0.42, "end": 0.61, "confidence": 0.93}]
```

Times are seconds from the first frame. Words are in order of `start`. An empty list is valid and means recognition
ran and heard no words. The file is absent when recognition did not run or was refused.

## Validation

`FaceCapture.read` checks everything below and rejects the whole bundle on the first failure, with a message that
names the problem:

| Check | Message begins |
|---|---|
| `format` is this format | `The capture format is …` |
| `formatVersion` is at most 1 | `The capture uses formatVersion 2, but this importer reads up to formatVersion 1.` |
| file paths are plain relative names, not repeated | `The capture manifest names an unsafe or repeated file path` |
| total size is at most 1 GiB | `The capture is … bytes, above the 1 GiB limit.` |
| every file is present with the stated size | `The capture is missing …`, `… is N bytes, but the manifest says M.` |
| every file matches its SHA-256 | `SHA-256 mismatch for …` |
| `frames.bin` starts with `FCAP` | `frames.bin does not start with the FCAP magic.` |
| the header count matches the file size and the manifest | `Frame count mismatch: …` |
| every value is finite | `Frame N has a non-finite value in float K.` |
| timestamps strictly increase | `Timestamps are not strictly increasing at frame N` |
| coefficients are within 0 to 1, with 0.001 of slack | `Frame N coefficient jawOpen is 1.002, outside 0 to 1.` |
| emotion, language, neutral window, audio rate, word times | named in the message |

Unknown fields at the top level of the manifest and inside `studio` are kept and ignored. Unknown fields inside
`app`, `device`, `clock` and `files` entries are ignored and not kept if the bundle is rewritten. The importer never
rewrites a bundle: it copies the files as they are.

## Import into the studio

```
face-animation import-capture <bundle> --out <line.facetrack|line.json|line.csv|mask.gltf|mask.glb> [--project <file.faceproject>]
face-animation import-capture <bundle> --rig <rig.gltf|rig.glb> [--lip-contact source|fitted] [--blink-contact source|fitted] --out <animated.gltf|animated.glb> [--project <file.faceproject>]
face-animation capture-ranges <bundle> [--range FIRST:LAST|words:FIRST:LAST|longest]
```

Choose **File > Import Capture…**, or open a `.facecapture` from Finder. **Tracking quality** lists held
intervals. Select a time range to pause at its start and inspect the corresponding pose. For full takes and
excerpts, choose a new destination outside capture bundles. The viewer suggests `A-track.json` for an
animation from `A.facecapture`. The viewer, CLI and Swift capture writers reserve `A.json` and
`A.speech-info.json` beside that bundle for speech timing.

The conversion ([CaptureImport.swift](../Sources/Kit/CaptureImport.swift)):

1. **Resample** to an exact 60 Hz grid from the first frame's timestamp, with `1 + ceil(duration × 60)` frames.
   Coefficients and head angles are interpolated linearly, gaze by normalized linear interpolation. Only tracked
   frames are used. An interval of exactly 100 ms still interpolates, even when subtracting the capture clock's
   start time introduces a rounding error. Longer intervals hold the last tracked value and appear in the gap
   report. A tracked pose within half a microsecond of an output time takes precedence over a hold. This keeps
   the first recovered expression even if it lands on the rounded end of the track.
2. **Head.** The mean head rotation over the neutral window is the rest pose. Each frame's rotation is expressed
   relative to it and decomposed into X, Y and Z angles in radians for a rotation built as Z · Y · X, which is how
   the studio rebuilds it (`Engine.orientation`). ARKit's face frame and the studio's head frame are both taken to be
   +X toward the face's own left, +Y up and +Z out of the face, so no axis is flipped. That is an assumption about
   ARKit until the device check confirms it.
3. **Gaze.** The +Z axis of each eye transform, normalized. A vector that points backward is moved to the nearest
   forward direction and counted.
4. **Left and right** are the face's own sides in both ARKit and the studio. Names pass through unchanged.
5. **Emotion** comes from the prompt, or `neutral`. **Seed** is 0. The track format requires both and neither
   changes a captured frame.
6. The result is written by the studio's existing track writer and passes `face_open` in `Runtime/face.c`.

A capture longer than 600 s cannot become a track, because the track format stops there.

With `--project`, the bundle is copied to `captures/` beside the project file and recorded in the project's
`suite.references` with kind `capture`, role `capture-<first 12 characters of the capture id>` and the SHA-256 of its
`manifest.json`. The project must have history enabled (`face-animation history init <project>`). If the short role
already belongs to another asset, the studio uses the full capture UUID. Importing the same verified copy again
keeps its existing link and undo history.

The importer claims the finished export's filename before copying or linking a take. If another file arrives
first, the command leaves that file and project history untouched. If linking fails, the importer removes its
own unchanged export and preserves any replacement or edited file.

## Select an excerpt

The capture window opens on the complete take. Use **Playback and export** to choose a contiguous interval, keeping at least two samples. The indices are zero-based on the converted 60 Hz track. Both endpoints are included. The original recording, neutral head reference and saved project stay unchanged.

1. Open [Held.facecapture](../Examples/Held.facecapture) using **File → Import Capture…**. This example contains a five-second synthetic face signal and four artificial word timings. It has no microphone or camera data.
2. Scrub to a frame and use **Set In** or **Set Out**. With the playback slider focused, use the left and right arrow keys or VoiceOver adjustments to step through individual output frames. Refine a mark with its frame number or stepper. Its arrow button jumps to the mark. You can still scrub outside the selection. Play starts inside the marks and stops at the out frame.
3. **Longest span** chooses the most frames without a held pose, preferring the earliest span on a tie. **Other spans** lists the remaining runs of at least two samples. **Reset** restores the complete take.
4. With timed words available, use **Select Words…**. Select one or more rows. The range covers all intervening words, includes overlapping ends and expands to enclosing samples. A word extending outside the recording cannot be selected. Select *Look* and *left* in the example to get frames 139–248.
5. Amber bands show held poses. Turn on **Block exports with held frames** to require an uninterrupted selection. Export a new track, channel table, mask or animated rig. Range marks belong to the current window and are discarded when it closes.

**Link to Project…** and `--project` copy the original manifest and all files it lists, including any audio and transcript. Unlisted files stay behind. The studio checks the payloads again before reusing an existing project copy and refuses symbolic links. Only animation exports are trimmed. A range report contains indices and counts without the prompt, word text, device model or capture ID. The ordinary import summary still describes the full take and can contain private details.

### Inspect and export from Terminal

Both `import-capture` commands accept `--range FIRST:LAST`, `--range words:FIRST:LAST` or `--range longest`. Word indices also start at zero. The default is the whole take. Use `--holds reject` to fail before writing or linking if any selected pose is held. The default, `--holds allow`, preserves those poses.

```sh
cli=.build/release/face-animation
take=Examples/Held.facecapture
mkdir -p build
work=$(mktemp -d "$PWD/build/excerpt.XXXXXXXX")
"$cli" capture-ranges "$take"
"$cli" capture-ranges "$take" --range words:2:3
"$cli" import-capture "$take" --range words:2:3 --holds reject --out "$work/Phrase.csv"
"$cli" import-capture "$take" --range longest --holds reject --out "$work/Look.facetrack"
"$cli" import-capture "$take" --range 120:297 --rig Examples/Sorrel.gltf --out "$work/Look.gltf"
"$cli" convert "$work/Look.facetrack" --rig Examples/Sorrel.gltf --out "$work/FromTrack.gltf"
cmp "$work/Look.gltf" "$work/FromTrack.gltf"
```

**How to read the result.** `selected` describes the requested interval. `held`, `uninterrupted` and `longest` describe the complete take. The example has 301 output frames, including 263 direct, three interpolated and 35 held samples. The longest uninterrupted run is frames 120–297, with 178 samples over 2.95 seconds. The tracking interruption between frames 90 and 120 accounts for 29 held samples. Three more at either edge fall below the 100 ms reporting threshold in **Tracking quality**.

- A direct sample lands on a tracked source timestamp within half a microsecond, accounting for timestamp rounding.
- An interpolated sample blends two tracked neighbours at most 100 ms apart. This includes normal resampling and short tracking losses. It is accepted in strict mode.
- A held sample repeats a pose across a longer tracking loss, before the first tracked sample or after the last. Classification follows the conversion path. A stationary face alone does not indicate a tracking loss.

Every excerpt starts at time zero and preserves the selected channel rows. FTRK stores integer microseconds. Duration rounds to the nearest representable value that preserves the frame count, including a partial final interval. The binary track and JSON retain both gaze vectors. glTF transfers eye motion through the rig’s morph channels.

### Reproducibility check

With the synthetic example above, all 10,858 Float32 values in the 178-frame excerpt matched the corresponding rows of the original track. The SwiftPM debug and release commands, standalone Xcode command and embedded command produced identical FTRK files. The two Sorrel glTF files compared byte for byte. The offscreen Metal test `sorrelCaptureExcerptMatchesOriginalPlayback` reconstructed the glTF and compared it to the original take at excerpt frames 0, 16, 44, 73, 132 and 177. All six 512 × 512 frames had zero differing pixels in this run. These checks cover the synthetic fixture only.

## Animate a rig from a take

Open **Morph Rig → Try Sorrel** in the capture window, or use **Open Morph Rig…** for your own
[self-contained glTF or GLB](Rigs.md#supported-rig-profile). Switch between the schematic and the rig to check
the result, drag to orbit and double-click to reset. Large rigs can skip preview frames during playback.
**Export → Animated Rig (glTF)…** writes the selected keys to a new JSON glTF file. **Animated Rig (GLB)…** writes the same performance with a binary buffer. The two mask options use the built-in mask. Both formats preserve the selected timing and omit the captured audio.

```sh
mkdir -p build
face-animation import-capture captures/Line.facecapture --rig Examples/Sorrel.gltf --out build/Take.gltf
face-animation import-capture Examples/Held.facecapture --range 120:297 --rig Examples/S11.glb \
  --lip-contact fitted --blink-contact fitted --out build/Look-Fitted.glb
```

**Try Textured Bust · S-11** enables [lip contact](Rigs.md#compare-s-11-lip-contact) and [blink fitting](Rigs.md#compare-s-11-blinks) in that window. Toggle **Morph Rig → Fit S-11 Lip Contact** and **Fit S-11 Blinks** separately. Clear both to see the measured source weights. Both CLI options default to `source`. Fitting changes only the rig preview and the selected rig export keys. The original take, tracking report and standalone face track stay unchanged.

The added clip contains 52 mapped facial weights and head rotation. It carries the measured performance and its
emotion label. The export embeds the rig and any existing assets or animations inside it. Audio, transcript and
device metadata from the capture stay out of the added clip. Review the result before sharing it. Keep the
original track if you need the separate gaze vectors.

Run `swift test --filter 'capturedRig|captureExports'` to check the workflow without an iPhone. A synthetic
three-second take is exported onto Sorrel and the reversed-order channel grid. The tests compare the direct
output byte for byte with both the viewer's writer and a separate track export followed by `convert --rig`.
They check all 52 weights and head rotations over 181 keys on each rig. On a Mac with Metal,
`swift test --filter sorrelCapturedAnimationMatchesPlayback` also compares six shader renders from the exported
animation with the viewer mesh for a synthetic five-second take. Set `FACE_RIG_PREVIEW_DIR` to a fresh, writable
folder to keep the six panels in `Capture.png`. The local 512 × 512 Metal comparison found zero differing pixels
at frames 0, 94, 120, 180, 252 and 274. The embedded and standalone Xcode CLIs also produced identical files on
both rigs over 301 keys. Device axis conventions remain unverified.

## Compare with a bake

```
face-animation compare-capture <bundle> (--speech <line.speech-info.json> | --track <track.facetrack|track.json>)
    [--emotion <name>] [--seed <number>] [--out <history.jsonl>]
```

The capture is imported as above and compared with the bake of the line, or with a track, over the time both cover.
The command prints the root-mean-square difference for five groups: jaw and mouth (27 coefficients), brows (5), eyes
and lids (14), head (three angles, radians) and gaze (the angle between the two gaze directions, degrees). It then
looks for the time offset within ±200 ms, in steps of a quarter frame, at which jaw and mouth agree best. A positive
offset means the bake is late. With `--speech`, the capture's own 24 kHz audio drives the bake's prosody when it has
the line's length.

The whole-line comparison includes the exact end of the shared recording once. For example, a 1.005 s take has
62 poses including a final 5 ms interval. At 1.0025 s the viewer and runtime play the midpoint of that interval
and normalize both gaze directions. If the other track ends later, the comparison samples it at 1.005 s.
Each offset uses the overlap after shifting the bake. Use **Review Alignment…** below to compare offsets
on a fixed set of reliable frames.

With `--out`, the seven numbers are appended to a `studio.bench` history as records with gate `capture-compare`
(`jawMouthRMS`, `browsRMS`, `eyesLidsRMS`, `headRMS`, `gazeRMS`, `absoluteOffset`, `jawMouthRMSAtOffset`), which
`face-animation bench report` reads. These records carry no installation identifier and no Git commit: they describe
a capture and a bake, not this Mac's speed.

In the app, **Speech > Reference Capture…** shows the capture's jaw, funnel and blink curves in a Reference lane under
the bake's, with the same numbers. A longer take is clipped to the line duration. A shorter take ends before the
right edge. A comparison requires at least half a second in common.

## Review alignment on reliable frames

Use this review when a performance starts late, ends early or loses tracking. The ordinary **Reference** lane and `compare-capture` continue to report the original whole-line comparison. **Review Alignment…** opens a separate, read-only analysis. It changes neither track and adds no benchmark records.

1. Open a project, then choose **More → Speech → Reference Capture…** and select [Held.facecapture](../Examples/Held.facecapture).
2. Choose **More → Speech → Review Alignment…**. The default comparison uses the open project. Select **Choose Track…** and open [Delayed.facetrack](../Examples/Delayed.facetrack) for a reproducible timing check. **Use Project** returns to the project's bake.
3. Read the signed offset and root-mean-square difference (RMS). Positive means the bake is late. In this synthetic case the bake is 83.33 ms late. Its jaw and mouth RMS falls from 0.10616 to zero when sampled five frames later.
4. **Channels** lists the 27 jaw and mouth coefficients, with the largest original RMS first. **Words** shows the residuals in each timed word, using the same offset throughout. In project mode, **Go to Word** moves the playhead to the word's original start. For an external track, the column shows its source time in seconds.
5. Select **Longest span**, **Frames** or **Words** to limit the investigation. Frame and word numbers are inclusive and start at zero. The selected range keeps its original clock. Use the full, untrimmed target when comparing part of a take.

### Command line

```sh
cli=.build/release/face-animation
take=Examples/Held.facecapture
target=Examples/Delayed.facetrack
"$cli" align-capture "$take" --track "$target" --require-offset
"$cli" align-capture "$take" --track "$target" --range words:2:3 --json
"$cli" align-capture "$take" --project Examples/Sample.faceproject --range longest --json
```

Supply exactly one of `--track` (FTRK or track JSON) or `--project` (including a project with saved history). The project path uses its current history revision. `--range` accepts the same `FIRST:LAST`, `words:FIRST:LAST` or `longest` notation as capture export. `--require-offset` fails when the review cannot identify one reliable offset. Without it, the report describes the limitation.

**Copy Review JSON** and `--json` expose the same `face.capture-alignment.v1` report. Word indices and start/end times are included. Prompt text, recognized words, device details, file paths and capture identifiers are omitted. Timing and channel measurements can still reveal characteristics of a performance. Review them before sharing.

### Which poses contribute

Held poses are excluded first. Every other selected pose must be inside the target at every possible offset from −200 to +200 ms. For a given target duration, that requires a source time from 200 ms through the target duration minus 200 ms. The search evaluates 97 shifts, including both endpoints, in quarter-frame increments (1/240 s). The target channels are interpolated at each shifted time. Every score uses exactly the same source rows. A shift cannot improve its score by dropping a difficult edge.

The five-second example has 301 frames. Tracking losses remove 35 held poses and the timing limits remove another 18, leaving 248 usable frames. Three of those bridge a short loss. The four word spans contribute 45, 25, 30 and 10 samples respectively. Each word uses the selected source times at or after its start and strictly before its end. Overlapping words can share samples. A word without a usable frame has no RMS value.

The review withholds the signed offset and aligned measurements in four cases.

| Outcome | Reason |
| --- | --- |
| `insufficientSupport` | Fewer than 31 usable samples or a span under half a second |
| `limitedMotion` | In either track, no jaw or mouth channel spans 0.01 of its normalized range on the usable rows at zero offset |
| `ambiguous` | Another candidate at least 50 ms away scores within the larger of 0.0001 RMS or 2% of the best RMS |
| `atLimit` | The best match is on the search boundary, so the true offset could lie outside it |

These are review heuristics. An apparent timing difference can also arise from different articulation. Where the search ran, the curve remains visible even if an offset was withheld. A dash means no estimate.

### Synthetic check

The included delayed track repeats the first pose for five extra frames and omits the final five, preserving the original duration. On this fixture the largest difference across 97 scores compared with an independent scalar calculation was below 4 × 10⁻¹⁶. In a separate test, perturbing only edge and held frames produced an ordinary jaw/mouth RMS of 0.07829 and a fixed-sample RMS of zero. Tests also cover early and late tracks, a repeated movement with multiple equal minima, a quiet phrase, very short support and exact boundary hits. These comparisons use synthetic samples. Timing accuracy on recorded performers remains unverified.

## Training set

```
face-animation capture-set <folder> --out <set.json>
```

Lists every `.facecapture` under the folder: its path, capture id, manifest hash, prompt, frame and gap counts, neutral
window, device, the 24 kHz audio path, the word timings, and a `<name>.speech-info.json` beside the bundle when one has
been supplied. Paths are relative to the folder that holds `set.json`. A bundle that fails validation is listed under
`skipped` with the reason. Keep captures under `captures/`, which Git ignores.

Choose a new JSON file or an existing version 1 set to refresh. Store the set outside individual capture bundles.
For a take named `A.facecapture`, reserve both `A.json` and `A.speech-info.json` beside it for speech timing.
The explicit `A.speech-info.json` takes priority. If an older viewer saved a valid animation track as
`A.json`, the set keeps the take without assigning that file as speech timing. Invalid timing still appears
under `skipped`. Scanning leaves all files in place.

## Local link and live preview

**File > Pair iPhone…** starts the studio's listener and shows a pairing code. The protocol is CompanionLink 1.0,
described at the top of [LinkProtocol.swift](../Sources/CompanionLink/LinkProtocol.swift); its files are pinned by
`script/companion-link-1.0.sha256` and shared unchanged with the other studios. A take sent this way is a bundle of
format `io.github.theisegoria.facecapture`: `manifest.json` first, then the files it lists. After approval it is saved
as `<captureId>.facecapture` in the app's `Captures` folder in Application Support and opened.

The live preview uses the link's live mode with format `io.github.theisegoria.facecapture.live`
([FaceLive.swift](../Sources/CompanionFormat/FaceLive.swift)):

```json
{"type":"event","name":"face","seq":12,"frame":"<base64 of one 424-byte frames.bin record>"}
{"type":"event","name":"ping","id":3}
{"type":"event","name":"pong","id":3}
```

The studio converts each frame as it converts a take, with the first tracked frame as the rest pose. The phone sends
a ping every second and shows the median round trip.
