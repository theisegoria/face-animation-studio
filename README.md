<img src="Resources/IconArtwork/Previews/Default-128.png" width="112" alt="">

# Face Animation Studio

Bake timed speech metadata into facial animation with a seeded performance.

[Replay a line with precomputed speech features](docs/Engine.md#replay-the-prosody-example) using the bundled JSON and JSONL fixtures. They include synthetic energy and pitch values and require no recording or speech service. The streamed and offline examples produce the same 96 poses.

Try [moving gaze](docs/Gaze.md), [reactive expressions](docs/Reactions.md), [sentence intensity](docs/EmotionArcs.md) and [Japanese kana timing](docs/Kana.md) with the silent examples. If you have the Mac disk image, drag the app to Applications and copy Examples to a writable folder before editing.

The speech provider chooses the emotion for a line and is the right place to assign different labels to individual sentences. Optional local text analysis only varies intensity within the selected label. The host posts reactions.

**Developer preview** · macOS 27 on Apple silicon · Swift 6 · Apache-2.0

## Try the sample

Open `FaceAnimationStudio.xcodeproj` with Xcode 27 and run the app, or use `./script/build_and_run.sh`. Open [Sample.faceproject](Examples/Sample.faceproject) from the File menu. The sample uses generated data and runs locally.

Scrub the performance and inspect the animated curves. Change emotion and compare mouth closures against timing data.

In **Gaze and posture**, choose **Add Snapshot…** to [direct a look at the playhead](docs/Gaze.md#author-a-look). Set up to eight moving points, turn the head, then release attention. The timeline shows which target the runtime selected. Load [Attention.targets.json](Examples/Attention.targets.json) with the [silent line](Examples/Silent.json) to try it. The same targets work with `bake`, `stream` and `stream-profile`.

Choose **More → Morph Rig → Try Textured Bust · S-11** to inspect a performance on a realistic head and shoulders. The head turns above stationary shoulders, with a smooth transition down the neck. Look at the lids, gaze and lip contacts in profile, then compare them with the black-on-white schematic. This fictional adult [sample by FaceNinja](https://faceninja.net/) uses [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The [asset notice](Examples/S11-LICENSE.txt) records the source and changes. The model is included and works offline. Choose **More → Animated Rig (GLB)…** to take a self-contained animated bust into a 3D editor. The 96-frame Prosody example uses about 42 MiB in this format.

On S-11, pause at an M, B or P and switch **More → Morph Rig → Fit S-11 Lip Contact** off and on. For a [blink comparison](docs/Rigs.md#compare-s-11-blinks), try the Prosody line with **Fear** and seed 42. Pause near 0.98 s and toggle **Fit S-11 Blinks**. The two controls work independently in the editor, capture viewer and animated rig exports. The face track and original capture stay unchanged. The [rig guide](docs/Rigs.md#compare-s-11-lip-contact) includes both CLI options.

Choose **More → Morph Rig → Try Sorrel** to see an original stylized head follow the line. Scrub across a blink, compare expressions, then choose **More → Animated Rig (glTF)…**. **Try Channel Grid** isolates each of the 52 weights. The [rig guide](docs/Rigs.md) includes a silent example, source asset checks and instructions for opening a local glTF or GLB.

Drag to orbit, use the zoom slider to inspect details, and double-click to reset the camera. Save the project to preserve the inputs. Export creates a separate runtime artifact.

### Fit S-11 contacts in a game

Choose **More → Morph Rig → Try Textured Bust · S-11**, then **Export S-11 Contact Profile…** in that menu. Load the resulting 1,972-byte profile once with the original compact bust. The [C99 and C++ example](Examples/S11Player.h) plays existing `.facetrack` files with separate lip and blink options. Every take can reuse the same rig and profile.

```sh
swift run -c release face-animation contact-profile Examples/S11.glb --out S11.facefit
./script/check_s11_runtime.sh
```

The [runtime guide](docs/Rigs.md#fit-s-11-during-playback) covers binding, live keys and test results. Keep the [FaceNinja attribution](Examples/S11-LICENSE.txt) with the rig and profile.

## Xcode

Open [FaceAnimationStudio.xcodeproj](FaceAnimationStudio.xcodeproj) directly. Select **My Mac** on Apple silicon. XcodeGen and a development team are unnecessary for local builds.

| Shared scheme | What to run |
| --- | --- |
| `FaceAnimationStudio` | ⌘R opens the editor. Choose File → Open Demo. ⌘U runs the kit tests. Product → Archive includes the CLI. |
| `FaceAnimationStudioCLI` | ⌘R runs `face-animation --help` in the debug console. Edit the Run arguments to try a command with an absolute sample path. |
| `FaceAnimationStudioTests` | ⌘U runs the Swift Testing suite without opening a document. |

The static library target `FaceAnimationStudioKit` contains the processing code used by all three schemes. It shares its sources with the Swift package. The checked-in project contains no machine-specific paths or signing team.

## Command line

```sh
swift build
cli="$(swift build --show-bin-path)/face-animation"
mkdir -p build
"$cli" inspect Examples/Sample.faceproject
"$cli" preview Examples/Sample.faceproject
"$cli" export Examples/Sample.faceproject --out build/Example.facetrack
"$cli" export Examples/Sample.faceproject --out build/Example.glb
"$cli" --help
```

`export` uses the editor's writers for `.facetrack`, `.json`, `.csv`, `.gltf` and `.glb`. Choose a path separate from the project and its linked assets. `demo` requires a new `.faceproject` file.

[Engine guide](docs/Engine.md) · [Runtime](Runtime) · [Architecture and roadmap](docs/Roadmap.md) · [Contributing](CONTRIBUTING.md) · [Packaging](docs/Release.md)

## Project history

After an edit, choose **Keep History** to save undo and redo with the `.faceproject` file. Use **Project History** in the toolbar to inspect edits, change the storage limit or relink a moved asset. Try editing a pose or a reaction. The CLI also edits [standalone styles](docs/StyleHistory.md) independently of a dialogue line, its timing and audio.

Open a writable copy of [History.faceproject](Examples/History.faceproject) to try it. Three edits are active. Choose **Edit → Redo** for “Add a timed reaction sequence”, then undo to return to the saved state.

The standalone [Performance.facestyle](Examples/Performance.facestyle) example has its own four-step history. Try `face-animation history list Examples/Performance.facestyle`.

A project with history may contain deleted data. Use the [history commands](docs/STUDIO_PROJECT.md) to make a clean copy of the current content before sharing.

```sh
mkdir -p build
work=$(mktemp -d "$PWD/build/history-demo.XXXXXXXX")
swift build -c release --product face-animation
cli=.build/release/face-animation
"$cli" history init Examples/Sample.faceproject --out "$work/Working.faceproject"
"$cli" history verify "$work/Working.faceproject"
"$cli" history extract "$work/Working.faceproject" --out "$work/Current.faceproject"
```

## Send to Game

Use **Send to Game** (⌥⌘L) to publish a snapshot into a local development channel. The [Studio Link guide](docs/STUDIOLINK.md) covers optional sending after save, file transfer and host acknowledgements. This tool supports `.facetrack` tracks and `.facestyle` presets. The [Live Face example](Examples/LiveFace/README.md) shows an actual 60 Hz host swapping tracks and keeping the previous pose through rejected updates. Run `./script/test_live_face.sh` to exercise it.

To send an existing asset, substitute its path in `face-animation link send Arc.facetrack --channel preview --id sample`. Use the returned sequence number with `face-animation link status --channel preview --seq 1`. Run `./script/check_link.sh` for an isolated sender and C99 receiver check. The inspection receiver deliberately rejects updates.

## Capture from iPhone

On iPhone, open **Library → Review** to play a saved take with its original audio. Scrub or step through recorded frames, skip the neutral countdown, and jump to the next tracking issue. The graph shows jaw opening, lip funnel and blinking. The shaded lead-in marks neutral. Orange columns mark unreliable frames. Word timings appear when available. Review works offline and never edits the recording.

An orange line above the graph marks more than 100 ms without a tracked pose. Tap **Next gap** to pause inside the interval. A sensor stall can leave this gap even when every recorded frame is reliable and the recorder dropped zero frames. Check the same interval in **Tracking quality** on the Mac before exporting.

**Send** and **Send to Mac** prepare a checked copy containing only the files listed for the recording. Other files you keep alongside it stay on the phone. Move extra files out of the package before deleting it. If a take has changed, reopen the Library and check it again.

If saving stops after the audio and frames are closed, open **Library → Interrupted saves → Recover take**. Face Capture verifies the files and saves a separate take. A previous performance stays intact. Interrupted word recognition can leave a recording without word timings. Recovery starts once a complete recording manifest exists. It cannot reconstruct frames that never reached disk.

[Face Capture](iOS) is the iPhone companion app. It records a read line as ARKit face coefficients, head pose, gaze and audio in a `.facecapture` bundle. Open a bundle from Finder or with **File > Import Capture…**, or run `face-animation import-capture Line.facecapture --out line.facetrack`. **Speech > Reference Capture…** shows a take under the bake of the same line and measures the difference, as does `face-animation compare-capture`. **File > Pair iPhone…** receives takes over the local network after you approve each one. The [capture format](docs/FACECAPTURE_FORMAT.md) covers the files, the conversion and the commands. A capture is a recording of a person: keep it under `captures/`, which Git ignores. What still needs an iPhone to check is listed in the [device checks](iOS/docs/DEVICE_CHECKS.md).

Use **More → Speech → Review Alignment…** after choosing a reference. [Compare timing](docs/FACECAPTURE_FORMAT.md#review-alignment-on-reliable-frames) against the project or a saved track on the same usable frames at every offset. The silent example `face-animation align-capture Examples/Held.facecapture --track Examples/Delayed.facetrack --json` recovers a five-frame delay and shows which mouth channels and timed words differ.

In the capture window, choose **Morph Rig → Try Sorrel** to review the take on a character. Select a held interval in **Tracking quality** to check for a gap, then use **Export → Animated Rig (glTF)…** to save a new glTF, or **Animated Rig (GLB)…** for a compact binary file. The same [direct export](docs/FACECAPTURE_FORMAT.md#animate-a-rig-from-a-take) works with any supported local rig.

Try [Held.facecapture](Examples/Held.facecapture), a silent synthetic take with tracking losses and four word markers. Use **Longest span** to isolate frames 120–297, or **Select Words…** to frame a phrase. [Playback and export ranges](docs/FACECAPTURE_FORMAT.md#select-an-excerpt) affect the animation only. Project links copy the entire recording.

## Local benchmarks

Run `face-animation bench` to record a local measurement. The [benchmark guide](docs/Benchmarks.md) explains how to compare measurements, combine histories and interpret alerts.

The CPU gate evaluates the built-in speech metadata fixture. It records pose evaluation time, the exact FTRK digest, maximum expression magnitude and blink count, then the streamed difference from the bake, the stream hold-back and the append time. It requires no external synthesiser or recording.

## Verification

Run `swift test` for package checks. Run `./script/verify_xcode.sh` to test all three shared schemes and compare the standalone and embedded commands. On a Mac with a graphical login, `./script/test.sh` also builds the application, checks sample reproducibility and export, opens the sample in a dedicated instance and waits for a completed offscreen Metal frame and verified test process exit. Use a new output path for each export.

| Check | Evidence |
| --- | --- |
| Build | Swift package and Xcode application |
| Tests | [Test sources](Tests) and the local verification script |
| Device | The smoke check covers a Mac GPU frame. External hardware and host-game behaviour require separate testing. |
| Reference | See the [engine guide](docs/Engine.md) for methods, limits and reproducible checks. |

This is a source preview. Published binaries, when available, are distributed through GitHub Releases.

## License

[Apache License 2.0](LICENSE) · [NOTICE](NOTICE) · [Third-party assets](THIRD_PARTY_NOTICES.md)
