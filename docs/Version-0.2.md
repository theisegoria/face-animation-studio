# Face Animation Studio 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `face-animation` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Direct attention, reactions and expression timing

The [existing performance](Engine.md) uses timed speech, twelve expressions, seeded blinks and gaze, 52 face channels, head angles and two gaze vectors. `FaceStream` emits stable frames and `Runtime/face.h` samples a baked track. Build a separate stateful C controller and matching Swift reference before adding live inputs. Keep precomputed playback and the existing 60 Hz frame layout available.

Specify `.facestyle` v2 in `FaceStyle.swift`’s format documentation and FTRK v2 before changing readers. The current v1 header is 32 bytes with a reserved zero word. Use an explicit, length-checked metadata section for `gazeTargets`, reaction kinds and `emotionArc`. Preserve the order of all 61 floats, extend JSON conversion and check C playback. Continue emitting identical v1 bytes when the new behaviours are off.

### 0.2-P0-1 · Track moving targets

**Source preview available.** The [snapshot editor](Gaze.md#author-a-look) and CLI author moving points and head poses, display the selected target and export reusable timelines. Live and baked outputs share one C controller through a Swift wrapper. Offline, streamed and exported rig checks are in the [gaze guide](Gaze.md#synthetic-checks). Independent visual review remains open.

First establish a single stationary target fixture and an explicit head-to-world convention. Add `face_set_targets` for up to eight world positions, velocities and salience values and `face_set_head_transform` for the host pose. Offer a target timeline in the editor and replay the same input from `face-animation`.

- Schedule attention using salience, dwell time and seeded glances. Expose amplitude-dependent saccade duration and peak speed, attention weights, pursuit and catch-up thresholds in the style’s `gaze` section. Default pursuit to 30°/s. Compensate for head rotation, aim each eye separately at close targets and couple lids to vertical gaze.
- Recruit the head after the eyes for shifts above 20°. Limit eye-in-head angles to 35°. For a target moving at 20°/s after initial latency and a fixed target with the head rotating sinusoidally at 20° and 1 Hz, require gaze error below 1°. Check peak speed within 5% of the chosen curve over 2–30° shifts.
- Check both sides of the head threshold, a target behind the head, disappearing targets and near convergence. Verify the ceiling every frame, identical output for repeated seeds and legacy pose equality for a single stationary forward target.

### 0.2-P0-2 · Events and sustained reactions

**Source preview available.** The [reaction guide](Reactions.md) documents the editor, C and Swift controllers, silent fixture, metadata, synthetic checks and limits. Character rig and perceptual review remain open.

Build on the closure tests and the stateful runtime. Let the host post `startle`, `flinch`, `pain_hit` and `exertion` with intensity and time through `face_post_reaction`. Use `face_set_state` for graded fear, pain and exhaustion. Store pose, onset, hold and decay by kind in the style’s `reactions` table.

Apply reactions after the line expression and before upper-face behaviour. Combine overlaps by per-channel maximum and preserve final mouth constraints. Startle combines a rapid blink, raised brows, stretched lips and head dip. Map pain to brow lowering, orbital tightening, upper-lip lift and eye closure. Fear draws raised brows together, lifts lids, stretches lips and increases blink and saccade rates.

Exercise every event and state at full strength across P/B/M and F/V, including a startle during closure and simultaneous fear and pain. Require the existing closure constraints, onset and decay within one frame at 60 Hz, deterministic output and exact legacy output when disabled. Check that the mapped pain score rises monotonically with intensity. Keep visual review separate from that numerical check.

### 0.2-P1-1 · Sentence-level emotion arcs

**Source preview available.** The [sentence intensity guide](EmotionArcs.md) covers opt-in text analysis, project and track formats, the CLI fixture and the flat fallback observed for Japanese. [Kana timing](Kana.md) supplies Japanese lines and sentence pauses from a reading without audio.

Keep the host’s line label authoritative and leave arcs off by default. First obtain optional line text and sentence-to-phoneme alignment. Check NaturalLanguage sentiment support with the installed SDK and each language, including English and Japanese. If supported, combine sentence scores with editable per-label intensifiers and negations. Ease intensity across aligned boundaries and save each start, end, multiplier and source in `emotionArc`. Missing text, alignment or language support gives a flat arc with a recorded reason.

Use constructed multi-sentence fixtures with expected directions. Measure agreement by language and set the lower regression limit at 80% of the observed baseline. Verify unchanged labels, intact closures, identical disabled output and no inferred reactions or speech generation.

## Shared suite work

Transport, benchmark and history code comes from the local `studio-suite` project. This tool includes its own copies and builds independently.

### 0.2-S1 · Local live link

**Available in the source preview.** [Studio Link 1.0](STUDIOLINK.md) supports `.facetrack` tracks and `.facestyle` presets. Use the toolbar, the 500 ms send-on-save option or `face-animation link send`. [Pinned files](../script/studio-link-1.0.sha256) cover the Swift sender, editor integration, C99 receiver and checks. The [Live Face example](../Examples/LiveFace/README.md) shows an actual 60 Hz host swapping tracks and keeping the previous pose through rejected updates. Run `./script/test_live_face.sh` to exercise it.

The shared test host saw 1,000 ordered tickets from two senders. A separate test exercised 1,000 process exits at 28 points in publication, including incomplete temporary writes. No committed payload was missing or had an incorrect CRC. The 60 Hz polling test measured about 9 ms median and 20 ms maximum from the start of the marker rename to a returned ticket on this Mac. This excludes export and any subsequent host work. No allocator callbacks or direct header allocations were detected after opening. System library internals were outside the measurement.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. Streamed versus baked deviation, stream hold-back and append time are recorded. The other additional metrics and long-duration gates remain proposed.

Add `face-animation bench [--gate cpu|gpu|long] [--out file]`. Record blink and gaze statistics, closure error, streamed versus baked deviation, runtime timing, pursuit error, reaction timing and arc agreement by language. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The standalone `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Project history

**Available in the source preview.** The [portable project format](STUDIO_PROJECT.md) stores an optional versioned history block in each `.faceproject` document. The window’s undo manager and `face-animation history` operate on the same saved cursor. The first edit offers to keep history. File links use relative paths and SHA-256 checks. Editing after undo discards the redo branch.

Try editing a pose or a reaction. The CLI also edits [standalone styles](StyleHistory.md) independently of a dialogue line, its timing and audio.

The local history covers edits that change the document. A separate CLI export or training run is independent. Record an external model or dataset explicitly with a file or manifest reference. Updating a reference is an undoable action. The linked asset stays intact.

## Migration and release evidence

The history schema has its own version. Existing readers still see their usual fields and tool format version. Test each reader against the included plain sample and an upgraded copy. Older writers can drop unknown fields on save. To keep the original project, use `history extract --original` with a fresh output path. For an inspection folder, use `history unpack`.

Run `./script/test_history.sh` for CLI checks or pass both the new and old executable paths to compare readers. Run `STUDIO_HISTORY_LONG=1 swift test -c release --filter projectHistoryReplay` for 1,000 sequences of 50 edits. Each sequence checks intermediate payloads through undo, redo and reopening. The short suite checks corruption, partial journal recovery, pruning and unchanged source files after failed edits. The shared sources and tests are pinned in `script/studio-project-1.0.sha256`.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
