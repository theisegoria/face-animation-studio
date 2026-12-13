# Animate a local morph rig

Open a line, choose **Morph Rig → Try Channel Grid** and scrub the playhead. Each of the 52 tiles rises with one facial weight. The [grid](../Examples/RigGrid.gltf) is an original diagnostic mesh with sparse deltas, interleaved colour and position data, and deliberately reversed target order. Its last target, `gridOffset`, stays at 0.25. This makes a mapping error visible without a character, camera or recording.

Use **Morph Rig → Open Morph Rig…** (⇧⌘R) for a self-contained glTF or GLB file. The editor reads the file locally off the main thread. Drag on **3D Rig** to orbit and double-click to reset. The active rig belongs to that window. Reopen it after reopening the document. Removing it restores the mask option. The schematic and command-line export work without Metal.

**Export → Animated Rig…** appends a clip to a **new** `.gltf` file. The export includes the source rig, embedded assets, metadata and previous clips. Check them before sharing. The project, undo history, style, FTRK and Studio Link payloads stay independent of the rig. **Export → Mask Animation…** still writes the procedural mask.

## Reproduce the silent check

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
- The default scene must contain exactly one reachable, unskinned mesh node with all 52 case-sensitive names in `mesh.extras.targetNames`. This naming convention is optional in general glTF files. Use 52–128 unique names, each at most 128 UTF-8 bytes. Each primitive needs the same complete target list.
- Use triangle primitives with Float32 VEC3 base and delta `POSITION` attributes. Dense, strided and sparse accessors work. Indices are optional unsigned 8-, 16- or 32-bit scalars. Limits are 64 primitives, 200,000 triangles and 4 million vertex–target pairs summed across the mesh. With 52 targets that allows 76,923 vertices.
- Give the mesh node separate translation, rotation and scale components. Ancestors may also use static matrices. Put the local origin at the intended rotation pivot. Head angles compose as the rest rotation times Z × Y × X. Extra weights use node defaults, then mesh defaults, then zero. The 52 animated weights are absolute.
- The viewport fits the selected mesh to frame. It rebuilds face normals and uses a flat material tint plus averaged `COLOR_0` values. Textures, other nodes and existing clips pass through export without being previewed. Dense morphing runs on the CPU and Metal draws the resulting triangles. Heavy rigs can drop preview frames.
- Export appends LINEAR weights and quaternion rotation for that node only. Existing buffers and clip indices retain their order. The last key lands at the line end. If two times coincide at Float32 precision, the later pose wins. Select the last clip in the receiving tool. Embedding GLB data as base64 and adding a clip can push the output over the input size limit.

## Portable runtime

An engine that already loads a rig can bind its ordered names once using `face_bind_morphs`. Initialize the destination with the node or mesh defaults, call `face_eval` into a separate 61-float pose, then `face_apply_morphs` into that destination. It replaces only the mapped slots. Keep the track data alive. The binding stores integer indices and retains no name pointers. The host applies head angles and handles geometry.

The [C99 check](../Tests/Runtime/morphs.c) supplies the grid names in their known order. Build it in the same shell.

```sh
cc -std=c99 -O2 -IRuntime Runtime/face.c Tests/Runtime/morphs.c -lm -o "$out/morphs"
"$out/morphs" "$out/Line.facetrack"
swift test -c release --filter 'importedRig|glbRoundTrip|rigRejects'
```

On the silent closure fixture the direct and converted files matched byte for byte. The portable evaluation and bind test matched all 5,088 exported weights over 96 samples, including the extra target. A local Apple silicon run averaged about 0.094 µs of CPU time per evaluation and remap over 500,000 iterations. This excludes file loading, mesh deformation and rendering. The optional offscreen Metal test rendered four distinct 512 × 512 frames with head motion disabled. The grid checks wiring and motion. Production rig cost and the naturalness of speech still need separate evaluation.
