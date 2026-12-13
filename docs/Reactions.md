# Reactive expressions · 0.2 source preview

## Try it without audio

Choose **Open Line** and load [Closures.speech-info.json](../Examples/Closures.speech-info.json). Expand **Reactions** in the inspector and choose **Try Demo**. It applies the same six events and state changes as [Reactions.json](../Examples/Reactions.json). Scrub to 0.10 s to see the eyes close during the initial M. At 1.05 s the sustained fear and pain poses overlap during B.

Choose a kind, scrub the playhead and set **Intensity**. **Add Cue** inserts a cue at that instant. For fear, pain or exhaustion, move forward and choose **Release** to fade the state out. The cue list seeks to individual changes. A minus button removes a cue and **Clear Cues** removes the timeline. Adding, removing and loading cues supports Undo. The narrow markers over the curves show cue times and intensities.

Edit attack, hold and decay times under **Envelope**. For fear you can also adjust the two rate multipliers. **Save Style** writes the pose and timing settings for use with another line. Save a separate 0.2 project copy to retain the timeline. Older builds reject version 2 documents.

From the project root, run the same performance through both CLI paths.

```sh
swift build -j 3
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build/reactions
"$cli" bake Examples/Closures.speech-info.json --reactions Examples/Reactions.json --out build/reactions/line.facetrack
"$cli" inspect build/reactions/line.facetrack
"$cli" convert build/reactions/line.facetrack --out build/reactions/line.json
"$cli" stream Examples/Closures.chunks.jsonl --reactions Examples/Reactions.json > build/reactions/stream.jsonl
```

Both commands accept `--style Performance.facestyle`. The bake command can combine `--targets Examples/Moving.targets.json` and `--reactions`. The streamed CLI reads a known timeline in advance. Post new events as they occur through the live host API.

## Timing and file contracts

A reaction timeline is a JSON array of cues ordered by nondecreasing `time` in seconds. Each cue has a `kind` and an `intensity` from 0 to 1. A single line can span up to 600 seconds. Event kinds are `startle`, `flinch`, `pain_hit` and `exertion`. State kinds are `fear`, `pain` and `exhaustion`. A state stays active until another cue for the same kind changes its level. Set intensity to zero to release it.

Version 2 `.faceproject` files add optional `reactionCues` and `reactionStyles`. The v2 `.facestyle` file carries a `reactions` dictionary keyed by the seven kinds. Each entry has a sparse `pose` of channel weights, a positive X rotation `headDip` in radians, `onset`, `hold` and `decay` in seconds, and `blinkRate` and `saccadeRate` multipliers. State cues control their own hold duration. The timeline stays with the project when a style changes.

FTRK v2 keeps the [12-byte extension](Gaze.md) and all 61 floats of each frame. Offset 32 is a UInt32 gaze flag (0 or 1). At offset 36, bits 0…6 mark startle, flinch, pain_hit, exertion, fear, pain and exhaustion respectively. Offset 40 stays zero. All words are little-endian. Unknown bits and an empty extension are invalid. Track JSON carries the same names in `reactionKinds` in bit order. No timeline is embedded in a baked track. Target-free tracks without active reactions remain byte-identical to version 1 when [sentence intensity](EmotionArcs.md) is off.

## Live controls

Allocate one `face_reactions` per character and call `face_reactions_init`. The defaults are in [face.c](../Runtime/face.c). Obtain any one with `face_reaction_default`, edit the 52 weights and timings, then call `face_reaction_configure` before playback. For the Swift equivalent, create a `ReactionController` and supply a dictionary of `ReactionStyle` entries. Missing kinds keep their default settings.

- Post a one-shot event with `face_post_reaction(state, FACE_STARTLE, 1, seconds)`. Its weight eases up, holds, then eases down with cubic smoothstep.
- Set a persistent level with `face_set_state(state, FACE_FEAR, 0.8)` at the most recent controller time. Use `face_set_state_at` to advance to a precise change time. Changes start from the current interpolated weight. Repeating the same level does not restart the ramp.
- Call `face_reactions_step` with a fresh 61-float pose, an absolute time and one of `FACE_OPEN`, `FACE_BILABIAL` or `FACE_LABIODENTAL`. The controller applies the largest simultaneous contribution per channel. The strongest head dip adds to the base pitch. Supply lip contact explicitly to preserve the jaw, tongue, lip press and lower lip constraints. If your host adds articulation later, enforce contacts at the end of that pass.
- Read `blink_rate` and `saccade_rate` after the step and multiply your idle behavior time increments by those values. Swift exposes `blinkRate` and `saccadeRate`. The editor integrates them at 60 Hz. An explicit moving gaze target takes priority over idle glances. Head dip adds to the tracked pitch and can temporarily disturb fixation.
- Each operation that returns an integer reports success as 1. Reject late input, malformed weights and over-capacity queues. The C controller stores at most 64 simultaneous active or queued one-shot events and performs no heap allocation. Reinitialize it before jumping backward. The editor precomputes the overlay to allow random seeks. It accepts up to 36,001 cues per line and ignores cues after the line ends.

| Kind | Onset | Hold | Decay | Main channels |
| --- | ---: | ---: | ---: | --- |
| Startle | 33 ms | 50 ms | 160 ms | Blink, brow raise, lip stretch and head dip |
| Flinch | 50 ms | 60 ms | 180 ms | Brow lowering, blink, squint and lip press |
| Pain hit | 67 ms | 120 ms | 350 ms | Brow lowering, orbital tightening, upper lip lift and closure |
| Exertion | 100 ms | 180 ms | 300 ms | Brow lowering, squint, jaw and lip stretch |
| Fear | 120 ms | Until changed | 340 ms | Raised and drawn brows, wider eyes and lip stretch |
| Pain | 100 ms | Until changed | 400 ms | Sustained pain-hit pose |
| Exhaustion | 250 ms | Until changed | 550 ms | Drooping lids, frown, open jaw and head dip |

At full intensity fear scales the blink clock by 1.8 and idle glances by 1.65. Idle blinks are scheduled on that faster clock. A pause longer than 150 ms is mapped onto the same clock before a blink is moved into it, so the blink lands in the pause however far the clock has run ahead. Earlier builds compared the pause's line time with the blink clock. A bake with sustained fear before such a pause can therefore differ from an earlier build in its blink channels. Lines without sustained fear, and all the included examples, bake to the same bytes. The supported multiplier range is 1…4. Onset and decay accept 0…10 seconds, event hold accepts 0…30 seconds and pitch dip accepts 0…0.8 radians. The editor marks Japanese translations for review.

## Verification

```sh
swift test -j 3
mkdir -p build/reactions
xcrun clang -std=c99 -Wall -Wextra -Werror -IRuntime Runtime/face.c Tests/Runtime/reactions.c -o build/reactions/live
build/reactions/live
```

The [synthetic suite](../Tests/KitTests/ReactionTests.swift) checks all seven kinds at full intensity across P/B/M and F/V. All 35 combinations preserved contacts. The largest observed onset or decay discrepancy was 16.33 ms at 60 Hz. The closure fixture produced 96 streamed frames matching offline output exactly. With full fear from 0.2 s over a 26.4 s line and 40 seeds, the blink clock ran up to 20.9 s ahead. All 16 blinks moved into a pause closed the lids on a sample inside that pause, and each streamed line equalled its bake. The standalone [C example](../Tests/Runtime/reactions.c) exercises 121 poses, including two simultaneous states and release.

A numerical consistency test sums brow lowering, the stronger of cheek tightening and squint, the stronger of upper-lip lift and nose sneer, and blink weight. The sum increased at each of 11 equally spaced pain levels. It measures the authored channel mapping only. Perceptual review on character rigs remains open.
