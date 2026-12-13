# Face Animation Studio architecture and roadmap

See the [0.2 plan](Version-0.2.md) for proposed features, migration and acceptance tests.

The document window and `face-animation` share StudioKit. The front end owns selection, camera and playback. The kit owns project decoding, the processing pipeline, preview geometry and export. The game-facing reader lives in `Runtime`. The app does not need a game checkout.

A `.faceproject` project is a versioned JSON document with the tool identifier, a name, numerical controls and optional embedded input. Imports may contain private data. Inspect a project before sharing it. `.facetrack` is the runtime export. The [engine guide](Engine.md) covers the format and supported inputs.

## Validation and development priorities

These are targets for continued development. A passing demo covers only the included fixture.

1. Alignment and closure constraints are checked on synthetic English and Japanese timings. The [kana guide](Kana.md) lists the measurements. Review by a Japanese speaker and validation against recorded speech remain open.
2. Streaming has a stated bound of 136.7 ms behind the received timing, equal samples to the offline bake and a per-append cost that does not grow with the line. The [engine guide](Engine.md#latency-bound) lists the measurements. End-to-end latency with a live speech provider and audio device remains open.
3. Measure runtime evaluation on production rigs.
