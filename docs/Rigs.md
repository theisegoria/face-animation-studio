# Animate a local morph rig

## Inspect the textured bust

Open the [sample line](../Examples/Sample.faceproject) and choose **Morph Rig → Try Textured Bust · S-11** in the editor. The same menu is available when reviewing a captured take. Use **Schematic** to isolate motion as black lines on white and **3D Rig** to check eyelid closures, cheek movement, gaze and lip contact. Drag to orbit and use the zoom slider for close inspection. Removing the rig restores the procedural 3D mask.

[FaceNinja](https://faceninja.net/) created S-11, a fictional adult. This [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) adaptation contains 32,211 vertices and 62,498 triangles in six parts. It includes a head, neck, shoulders, two eyes, two transparent corneas and a mouth interior. There is no hair mesh. The shoulder joint stays still while the head turns around an upper-neck pivot. The neck blends the two movements. The eyes, corneas and mouth interior follow the skull. The supplied facial targets can also deform the throat and chest slightly during speech. Examine contacts during fast changes in speech, especially combinations of jaw and tongue shapes. There is no collision solver.

The [compact example](../Examples/S11.glb) retains the 4K skin colour map. The [asset notice](../Examples/S11-LICENSE.txt) describes the original data, the 2K normal map, the mouth shading and the sparse storage of the 52 position targets. Animated exports retain the asset credit. Credit FaceNinja and include the licence link and changes when redistributing a derivative.

From the repository root, run this example to create a 96-frame clip and reopen it with the same reader.

```sh
cli=.build/release/face-animation
work=$(mktemp -d)
"$cli" rig-info Examples/S11.glb
"$cli" bake Examples/Prosody.speech-info.json --rig Examples/S11.glb --out "$work/Prosody.gltf"
"$cli" rig-info "$work/Prosody.gltf"
"$cli" bake Examples/Prosody.speech-info.json --rig Examples/S11.glb --out "$work/Prosody.glb"
"$cli" rig-info "$work/Prosody.glb"
```

The same 96-frame performance occupied 58,655,436 bytes as embedded JSON glTF and 44,015,284 bytes as binary GLB. Both files include the rig and textures. The reader accepts files up to 64 MiB. A long embedded glTF can exceed that limit. For longer clips, use a separate track and bind the model once in your engine.

Maintainers can reproduce the asset from the specific GLB linked in the notice using `python3 script/prepare_s11.py ORIGINAL.glb NEW.glb`. To compare the source, the included model and the exported Prosody clip, run `python3 script/check_s11.py ORIGINAL.glb Examples/S11.glb "$work/Prosody.gltf"`. The checks compare all 312 position arrays, indices, UVs, normals and nine unchanged texture files. They also verify the head and shoulder transforms, skin weights and animation destinations. The packing and source audit scripts use the Python 3.10+ standard library. Running the app and CLI requires no Python or network access.

## Compare S-11 lip contact

Choose **Morph Rig → Try Textured Bust · S-11** in the editor or the capture viewer. **Fit S-11 Lip Contact** starts on for this sample. Pause on a consonant and toggle the setting to compare the lips at the same time and camera angle. In the [Prosody example](../Examples/Prosody.speech-info.json), inspect M at frame 4, F at 23, B at 65 and the open vowel at 76. Frame numbers start at zero.

**Open Morph Rig…** starts with the source weights. The toggle appears only for a byte-identical copy of the supplied S11.glb, checked against the [published SHA-256](../Examples/S11-LICENSE.txt). Renaming the file is fine. A modified rig or an exported animation requires the original S11.glb for another fitted export. The setting belongs to the window. It affects **Animated Rig** GLB and glTF exports, and leaves the original project, recorded take, channel meters, FTRK and mask exports unchanged.

The CLI defaults to the source weights. Use `--lip-contact fitted` with `bake`, `convert` or `import-capture` to fit only the lips. Add [`--blink-contact fitted`](#compare-s-11-blinks) for both adjustments. Each export needs a new destination.

```sh
"$cli" bake Examples/Prosody.speech-info.json --out "$work/Prosody.facetrack"
"$cli" convert "$work/Prosody.facetrack" --rig Examples/S11.glb \
  --lip-contact fitted --out "$work/Prosody-Fitted.glb"
"$cli" bake Examples/Closures.speech-info.json --emotion happy --seed 42 \
  --targets Examples/Moving.targets.json --reactions Examples/Reactions.json \
  --rig Examples/S11.glb --lip-contact fitted --out "$work/Reaction-Fitted.gltf"
```

On S-11, a full `mouthClose` offsets an open jaw. When speech already shuts the jaw, the lower lip can fold through the upper lip. The fit measures the signed vertical distance at five pairs of vertices in the head's local coordinates, weighting the central pair most heavily. It reduces excess `mouthClose` travel first and then, if necessary, part of `mouthShrugLower`. A rolled lip on F or V gets a little more clearance. The other 50 facial channels and the head keys are unchanged. Preview fits the 60 Hz keys before interpolating their weights. A fitted export marks the new animation with `extras.s11LipContact` set to `fitted`.

This is an approximation of the central lip seam. A small negative value allows compression. It cannot guarantee clearance at the corners, teeth or tongue. Check strong expressions from more than one angle. The portable C runtime still applies the source track directly. Use the fitted clip when a receiving tool needs these adjustments.

## Compare S-11 blinks

Open the [Prosody line](../Examples/Prosody.speech-info.json), set **Fear** or **Surprise** and choose seed 42. Choose **Morph Rig → Try Textured Bust · S-11**. Pause around 0.98 s, zoom in on both eyes and switch **Fit S-11 Blinks** off and on. The wide expression holds a narrow strip of white between the lids even at the peak of this blink. Fitting closes that strip while keeping the gaze and blink timing. Test a wink in the [capture viewer](FACECAPTURE_FORMAT.md#animate-a-rig-from-a-take) to check the two sides separately.

The built-in S-11 example starts with both adjustments enabled. **Open Morph Rig…** starts with both off. The same asset check, window scope and export rules apply to both. The CLI accepts `--blink-contact source` or `--blink-contact fitted` on the same three commands as the lip option. These commands compare just the eyelids while keeping lip contact fitted in both exports.

```sh
"$cli" bake Examples/Prosody.speech-info.json --seed 42 --emotion fear --out "$work/Fear.facetrack"
"$cli" convert "$work/Fear.facetrack" --rig Examples/S11.glb \
  --lip-contact fitted --blink-contact source --out "$work/Fear-Lips.glb"
"$cli" convert "$work/Fear.facetrack" --rig Examples/S11.glb \
  --lip-contact fitted --blink-contact fitted --out "$work/Fear-Both.glb"
```

For each eye, the fit measures the vertical gap between a pair of lid vertices in head coordinates. It uses the authored blink at the incoming weight as its target, with extra clearance for upward and sideways looks. The adjustment fades in from 45% to 95% blink. It first releases excess `eyeWide`, then uses `eyeSquint` and, at extreme angles, up to 0.34 additional `cheekSquint`. Those three shapes leave the eyes and corneas fixed. The original blink, gaze, head motion and all recorded channels are preserved. The fitted animation gets `extras.s11BlinkContact` set to `fitted`.

This is a fit for the supplied mesh. A small negative gap represents compression at the measured seam. Inspect extreme poses from several angles, since one pair of vertices cannot certify the entire eyelid or detect every collision. The fit applies to 60 Hz keys before interpolation. Use the exported animation if your runtime needs the adjusted shape weights.

Run `swift test -c release --filter s11BlinkContact` to check expressions, captures and both rig formats. On an Apple silicon Mac with Xcode and Metal, run `FACE_BLINK_RESULTS="$work/eyes" ./script/check_s11_blinks.sh` to save close-ups. The check compares a normal render with one omitting the two eyes and corneas. At frame 59 of the Fear line, the central gaps fell from 0.93 and 1.03 mm to −0.51 and −0.42 mm. At 1440 × 1440, 711 pixels showed the eye surfaces before fitting and none after. The same test covers neutral, pain, surprise and eight one-sided winks.

## Other rigs

Open a line and choose **Morph Rig → Try Sorrel**. Drag on the face to check the eyelids and the mouth in profile. The [Sorrel mesh](../Examples/Sorrel.gltf) includes swept hair, a brass pin pair, a high collar, separate lids and irises, articulated lips, teeth and a tongue. The left and right names refer to the character's own sides. Select **Export → Animated Rig (glTF)…** to save the active performance as glTF.

Open a line, choose **Morph Rig → Try Channel Grid** and scrub the playhead. Each of the 52 tiles rises with one facial weight. The [grid](../Examples/RigGrid.gltf) is an original diagnostic mesh with sparse deltas, interleaved colour and position data, and deliberately reversed target order. Its last target, `gridOffset`, stays at 0.25. This makes a mapping error visible without a character, camera or recording.

Use **Morph Rig → Open Morph Rig…** (⇧⌘R) for a self-contained glTF or GLB file. The editor reads the file locally off the main thread. Drag on **3D Rig** to orbit and double-click to reset. The active rig belongs to that window. Reopen it after reopening the document. Removing it restores the mask option. The schematic and command-line export work without Metal.

**Export → Animated Rig (GLB)…** saves a binary `.glb`. **Export → Animated Rig (glTF)…** saves a JSON `.gltf`. Both append a clip to a **new** file. The export includes the source rig, embedded assets, metadata and previous clips. Check them before sharing. The project, undo history, style, FTRK and Studio Link payloads stay independent of the rig. **Mask Animation (glTF)…** and **Mask Animation (GLB)…** write the procedural mask in the same two formats.

For a recorded take, open **File → Import Capture…**, attach the same rig and use **Export → Animated Rig (glTF)…**.
The [capture guide](FACECAPTURE_FORMAT.md#animate-a-rig-from-a-take) covers the direct CLI command, privacy and tracking gaps.

## Follow a moving target with Sorrel

Run from the repository root. This silent performance combines a moving gaze target, a startle, a second target and a switch from a closed lip contact to an open vowel.

```sh
swift build -c release --product face-animation
cli=.build/release/face-animation
mkdir -p build
out=$(mktemp -d "$PWD/build/sorrel.XXXXXXXX")
"$cli" rig-info Examples/Sorrel.gltf
"$cli" bake Examples/Closures.speech-info.json --emotion happy --seed 42 \
  --targets Examples/Moving.targets.json --reactions Examples/Reactions.json \
  --rig Examples/Sorrel.gltf --out "$out/Handoff.gltf"
FACE_RIG_PREVIEW_DIR="$out" swift test --filter sorrel
```

On a Mac with Metal, open `Hand-off.png` in that folder. The six panels use zero-based frames 6, 17, 24, 42, 66 and 76, in reading order. Watch the blink at frame 6, the turn towards the second target at 66 and the wider jaw opening by 76. The test reconstructs the mesh from the exported weight and rotation accessors, then renders it with the editor's shader. The other sheets isolate facial controls, single expressions and the same line at two viewing angles.

The original model has 7,456 vertices, 11,976 triangles and 52 distinct sparse position targets. The [NOTICE](../NOTICE) and [Apache 2.0 license](../LICENSE) cover the asset. It is built for expression studies. Adjust its scale before attaching it to a body. Its overlapping surfaces and additive keys can intersect at extreme combinations. It has no skeleton or corrective solver.

### What the checks establish

The tests require different geometry for all 52 controls. They check the separation of lip landmarks at open and closed contacts and ensure the lids cover the pupils without moving them. In the local 512 × 512 Metal run, both visible iris regions moved over 15 pixels on horizontal gaze and disappeared on a blink. All six exported panels matched the corresponding in-memory previews pixel for pixel. An independent headless Blender 5.2.1 import at 60 Hz reproduced all 4,992 facial weights across 96 samples of this line. Sample 95 is at the exact 1.58-second endpoint. These checks measure animation transfer and visibility. They leave visual appeal and speech naturalness to the viewer.

The model works offline without Blender. The optional source generator `script/build_sorrel.py` in the repository constructs the geometry, vertex colours and shape keys in Blender and writes a sparse self-contained glTF. The following command requires a local Blender installation and a fresh output name.

```sh
blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
  --python script/build_sorrel.py -- "$out/Rebuilt.gltf"
cmp Examples/Sorrel.gltf "$out/Rebuilt.gltf"
```

Matching bytes were observed on the same Blender build and Mac. Floating-point rounding can differ between systems.

## Reproduce the silent grid check

Run from the repository root with the current source build.

```sh
swift build -c release --product face-animation
cli=.build/release/face-animation
mkdir -p build
out=$(mktemp -d "$PWD/build/grid.XXXXXXXX")
"$cli" rig-info Examples/RigGrid.gltf
"$cli" bake Examples/Closures.speech-info.json --emotion happy --seed 77 --out "$out/Line.facetrack"
"$cli" convert "$out/Line.facetrack" --rig Examples/RigGrid.gltf --out "$out/Line.gltf"
"$cli" bake Examples/Closures.speech-info.json --emotion happy --seed 77 --rig Examples/RigGrid.gltf --out "$out/Direct.gltf"
cmp "$out/Line.gltf" "$out/Direct.gltf"
"$cli" rig-info "$out/Line.gltf"
```

For an edited project, first use `face-animation export Line.faceproject --out Line.facetrack`. The converter accepts FTRK or track JSON. `rig-info` reports the zero-based scene node, primitive, vertex and triangle counts, names in mesh order and the target slot for each channel in [track order](track.schema.json). For example, channel zero on the grid maps to slot 51.

## Supported rig profile

The reader implements a bounded subset of [glTF 2.0](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html). Validate the complete asset separately before shipping.

- Use a local file up to 64 MiB with embedded buffers and images. GLB requires JSON and BIN chunks. External buffers, external image references and required extensions are rejected. The loader never follows links in the file.
- The default scene must contain exactly one reachable mesh node with all 52 case-sensitive names in `mesh.extras.targetNames`. This naming convention is optional in general glTF files. Use 52–128 unique names, each at most 128 UTF-8 bytes. Each primitive needs the same complete target list.
- Use triangle primitives with Float32 VEC3 base and delta `POSITION` attributes. Dense, strided and sparse accessors work. Indices are optional unsigned 8-, 16- or 32-bit scalars. Limits are 64 primitives, 200,000 triangles and 4 million vertex–target pairs summed across the mesh. With 52 targets that allows 76,923 vertices.
- Use separate translation, rotation and scale on the facial mesh. Ancestors may use static matrices. For an unskinned mesh, put the local origin at the intended rotation pivot. For a skinned mesh, the joints supply the world transforms. Head angles compose as the animated node's rest rotation times Z × Y × X. Extra weights use node defaults, then mesh defaults, then zero. The 52 animated weights are absolute.
- An optional skin can reference 1–256 distinct joints in one reachable hierarchy. Name exactly one joint `Head` (case insensitive) and use separate translation, rotation and scale on it. Child joints retain their local rest poses and follow the head. Attach the shoulders outside the head subtree. Use one `JOINTS_0` and `WEIGHTS_0` VEC4 pair per primitive. Joint indices are unsigned bytes or shorts. Weights are Float32 or normalised unsigned bytes or shorts and must sum to one. The optional inverse bind accessor is a Float32 MAT4 array in joint order. Without it the reader uses identity matrices. Extra influence sets are rejected.
- With supported maps the viewport recomputes smooth normals after deformation. It uses embedded PNG or JPEG textures with `TEXCOORD_0`, sRGB base colour, tangent-space normals, green-channel roughness, vertex colours and an alpha-blended pass for transparent surfaces. Maps are limited to 4096 pixels per side and 48 megapixels total. The decoder never resolves external files. Untextured rigs keep the flat vertex-colour path.
- The preview uses studio lighting. It does not reproduce all glTF material extensions, alternative UV sets, texture transforms, other nodes or existing animation clips. Original assets pass through export. Morphing runs on the CPU and Metal draws the resulting triangles. Large rigs can drop preview frames.
- Export appends LINEAR weights on the mesh node and quaternion rotation on the head joint or, for an unskinned rig, the mesh node. The `rig-info` field `headJoint` identifies the animated joint when present. Existing buffers and clip indices retain their order. The last key lands at the line end. If two times coincide at Float32 precision, the later pose wins. Select the last clip in the receiving tool. JSON glTF encodes embedded buffers as base64. Binary GLB puts the first buffer and aligned key data in its binary chunk and keeps secondary embedded data URIs in place. Adding a clip can push either format over the input size limit.

## Check the articulated bust

The two-joint S-11 adaptation uses an upper-neck pivot at (0, −0.026, −0.006) metres in the original model space. It holds 885 vertices on the shoulders, blends 1,647 along the neck and places the other 29,679 on the head. The rest-pose weights stay constant during a jaw opening. A 34° yaw test with pitch, roll, a partial blink and a 70% jaw opening checked the vertex positions against the pivot and the shoulder anchors.

A separate Blender 5.2.1 import of the exported Prosody line at 60 Hz checked 4,992 facial weights and 3,092,256 evaluated vertex positions over 96 frames. The JSON and binary exports each matched the expected weights exactly. The maximum position difference against an independent calculation from the same track, joint weights and morphs was below 0.0001 mm. This checks the transfer into that importer. It does not measure how natural the animation looks or how another engine interpolates between keys.

For the fitted Prosody GLB, Blender independently calculated the adjustment from the original FTRK and mesh. It matched all 4,992 weights, including 51 changes across 43 frames. The most negative weighted lip distance went from −33.15 mm to −0.46 mm. The largest vertex discrepancy was below 0.0001 mm. The source GLB kept every original weight. Run `swift test --filter s11LipContact` for the geometry, export and capture checks.

An offscreen Metal comparison rendered both versions of the Prosody and moving-target examples at 768 × 768. The fitted and source previews matched their respective exported facial weights pixel for pixel at all 192 keys. The two versions differed on 43 Prosody frames and 38 moving-target frames. These are comparisons at sample times, with the same camera and head rotation. Review motion between the keys in the receiving editor as well.

To repeat the independent comparisons, use the source and fitted exports from the examples above. The optional check runs inside Blender and uses its bundled numerical libraries.

```sh
blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
  --python script/check_s11_blender.py -- "$work/Prosody.gltf" "$work/Prosody.facetrack"
blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
  --python script/check_s11_blender.py -- "$work/Prosody-Fitted.glb" "$work/Prosody.facetrack" --fitted
blender --background --factory-startup --disable-autoexec --python-exit-code 1 \
  --python script/check_s11_blender.py -- "$work/Fear-Both.glb" "$work/Fear.facetrack" --fitted --blinks
```

Blender 5.2.1 evaluated all four settings on the Fear example. The source retained every weight. Lip fitting changed 50 weights, blink fitting changed 10 and combining the two changed 60. The independently reconstructed weights matched all 19,968 checks. Across 12,369,024 vertex positions, the largest discrepancy was below 0.0001 mm.

## Portable runtime

An engine that already loads a rig can bind its ordered names once using `face_bind_morphs`. Initialize the destination with the node or mesh defaults, call `face_eval` into a separate 61-float pose, then `face_apply_morphs` into that destination. It replaces only the mapped slots. Keep the track data alive. The binding stores integer indices and retains no name pointers. The host applies head angles and handles geometry. When using a skin, apply the shape deltas before skinning and send head rotation to the head joint. Keep its original local translation and scale.

The [C99 check](../Tests/Runtime/morphs.c) supplies the grid names in their known order. Build it in the same shell.

```sh
cc -std=c99 -O2 -IRuntime Runtime/face.c Tests/Runtime/morphs.c -lm -o "$out/morphs"
"$out/morphs" "$out/Line.facetrack"
swift test -c release --filter 'importedRig|glbRoundTrip|rigRejects'
```

On the silent closure fixture the direct and converted files matched byte for byte. The portable evaluation and bind test matched all 5,088 exported weights over 96 samples, including the extra target. A local Apple silicon run averaged about 0.094 µs of CPU time per evaluation and remap over 500,000 iterations. This excludes file loading, mesh deformation and rendering. The optional offscreen Metal test rendered four distinct 512 × 512 frames with head motion disabled. The grid checks wiring and motion. Production rig cost and the naturalness of speech still need separate evaluation.
