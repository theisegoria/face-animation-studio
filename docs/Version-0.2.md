# Face Animation Studio 0.2 plan

**Proposed work.** The commands, formats and acceptance targets below describe future changes. The [roadmap](Roadmap.md) and [engine guide](Engine.md) describe the starting point. Keep the native macOS 27 SwiftUI app and `face-animation` on one offline StudioKit implementation. Resolve each prerequisite before starting its dependent feature. P0 covers the core workflow, followed by P1 integration and any P2 calibration.

## Direct attention, reactions and expression timing

The [existing performance](Engine.md) uses timed speech, twelve expressions, seeded blinks and gaze, 52 face channels, head angles and two gaze vectors. `FaceStream` emits stable frames and `Runtime/face.h` samples a baked track. Build a separate stateful C controller and matching Swift reference before adding live inputs. Keep precomputed playback and the existing 60 Hz frame layout available.

Specify `.facestyle` v2 in `FaceStyle.swift`’s format documentation and FTRK v2 before changing readers. The current v1 header is 32 bytes with a reserved zero word. Use an explicit, length-checked metadata section for `gazeTargets`, reaction kinds and `emotionArc`. Preserve the order of all 61 floats, extend JSON conversion and check C playback. Continue emitting identical v1 bytes when the new behaviours are off.

### 0.2-P0-1 · Track moving targets

**Source preview available.** See [moving gaze](Gaze.md) for the replay fixture, C99 and Swift APIs, documented v2 formats, numerical checks and limits. Live and baked outputs share one C controller through a Swift wrapper. Independent visual review remains open.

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

**Source preview available.** The [sentence intensity guide](EmotionArcs.md) covers opt-in text analysis, project and track formats, the CLI fixture and the flat fallback observed for Japanese.

Keep the host’s line label authoritative and leave arcs off by default. First obtain optional line text and sentence-to-phoneme alignment. Check NaturalLanguage sentiment support with the installed SDK and each language, including English and Japanese. If supported, combine sentence scores with editable per-label intensifiers and negations. Ease intensity across aligned boundaries and save each start, end, multiplier and source in `emotionArc`. Missing text, alignment or language support gives a flat arc with a recorded reason.

Use constructed multi-sentence fixtures with expected directions. Measure agreement by language and set the lower regression limit at 80% of the observed baseline. Verify unchanged labels, intact closures, identical disabled output and no inferred reactions or speech generation.

## Shared suite work

Define the three contracts first in a proposed `studio-suite` package with a C99 header, Swift utilities and conformance vectors. Pin each imported file by version and SHA-256. Test the vendored vectors here so this project can build independently. The work below is part of this tool’s 0.2 scope.

### 0.2-S1 · Local live link

Send `facestyle` and `facetrack` for validated `.facestyle` and `.facetrack` as presentation data. Exclude source speech, private text, project history and authoring paths. Add **Send to Game**, a channel picker, the last acknowledgement and optional send-on-save with a 500 ms debounce. Expose `face-animation link send <asset> --channel <name>`. Use a watched `StudioLink/<channel>` folder in per-user Application Support, with no network or socket. Aim for a visible change within one second.

Specify `STUDIOLINK.md`. Flush and atomically rename the staged asset before publishing its ticket the same way. Use sorted JSON `studiolink.ticket` schema 1 with sender identity, monotonically increasing 64-bit `seq`, tool and version, `assetKind`, stable `assetId`, relative path, byte count, CRC32, format version and authority. Retain at most 32 tickets per asset, removing only sender-owned data. The single-threaded `studiolink.h` receiver has no global state and exposes `sl_open`, `sl_poll` and `sl_ack`. The host validates the asset, chooses a frame boundary and returns applied or rejected with a reason. Only the authoritative host may accept simulation changes.

Test 1,000 tickets across two senders in per-sender order and 1,000 interrupted writes with zero incomplete published assets. Require rejection acknowledgements for CRC and version errors, bounded offline retention and no allocations after warm-up. Measure rename-to-poll latency at 60 Hz against a 100 ms target and report idle polling cost.

### 0.2-S2 · Benchmark history

**Shared benchmark preview.** The [local benchmark guide](Benchmarks.md) lists the implemented metrics and the remaining noise limitations. Each CLI can generate a combined offline board. Additional metrics and long-duration gates remain proposed.

Add `face-animation bench [--gate cpu|gpu|long] [--out file]`. Record blink and gaze statistics, closure error, streamed versus baked deviation, runtime timing, pursuit error, reaction timing and arc agreement by language. Document stable metric IDs in the README. Append one `studio.bench` schema 1 JSON record per metric to ignored `.bench/history.jsonl` with tool version, commit or `unknown`, dirty flag, UTC date, machine model, chip, memory, OS, gate, metric, value, unit, better direction, item, threshold and seed.

The proposed `studio-bench` command emits deterministic Markdown and standalone HTML with inline SVG trends, latest values, bounds and status. Separate machines and gates. Use the previous five clean runs per metric, median baseline and noise equal to 1.4826 times median absolute deviation with a floor of 1% of the baseline magnitude. Flag a worsening beyond three noise units, any threshold breach or any exact hash change. Show insufficient history explicitly. Let `--fail-on-regression` return a failing status.

Check every injected shift of at least four noise units on seeded histories. Target fewer than 1% false alarms across 100 noise-only series of 50 runs. Report misses and false alarms before adopting the rule. Test machine isolation, a single changed hash, absent metrics and renames via an alias map and byte-identical board regeneration.

### 0.2-S3 · Project envelope and persistent undo

The current `.faceproject` is a flat JSON file. Keep its extension and embedded inputs. On first upgraded save, explain the change once and retain the original. Propose `version` 2 with an inline `suite` block and a project-specific companion directory for history and derived files. Define copy, rename and recovery behaviour before enabling migration. Keep export files independent of this directory.

Specify `STUDIO_PROJECT.md` with `studio.project` schema 1, project UUID, tool, tool format version, creating version and references by kind, role, relative path and SHA-256 of the file or folder manifest. Use CryptoKit for hashes. Identify stale references and offer explicit relinking.

Journal pose edits, language selection, expression settings, gaze changes, reaction envelopes and lexicon edits. Apply the envelope to editable `.facestyle` files too. Keep style operations independent of the line and any embedded speech. Store sequence, operation, parameters and before/after hashes in `history/journal.jsonl`, deduplicated bytes in `history/objects/<sha256>` and position in `history/head.json`. Integrate the window’s UndoManager and `face-animation history list|undo|redo|verify`. Verify by replaying from the oldest retained step. Editing after undo discards redo. Prune oldest images first at a default 2 GB budget. Undo changes pointers only for training runs and never removes datasets or exports.

Run 1,000 sequences of 50 edits covering at least five real operation kinds. Require byte-exact initial and final states after undo and redo across relaunch. Warn and ignore a torn final line, detect altered content and retain exact replay within the pruned range.

## Migration and release evidence

Write format specifications before changing writers. Generate small golden fixtures with the existing project and asset writers. Load them in new readers, check equivalent results with optional sections absent and reject malformed lengths and unsupported versions. `Project.read` in [Types.swift](../Sources/Kit/Types.swift) currently requires `version == 1`. Document the old reader’s rejection of a v2 project in a migration test. Provide and reopen a v1-compatible copy for representable content. Warn before omitting unsupported features.

Run the [release checks](Release.md), app and CLI fixtures, portable runtime tests and applicable hardware gates. Publish measured comparisons including failed targets, skipped gates and exact blockers. Keep the simpler reference as default when an approximation loses. List the pinned suite revision and observed feature status alongside the benchmark results. For comparisons needing an empirical limit, measure first and then allow 20% deterioration in the relevant direction. Keep hardware observations specific to the machine tested.
