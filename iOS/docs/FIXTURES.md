# Fixtures

Every automated test of Face Capture runs on synthetic data. No camera, microphone or recorded person is involved,
and no fixture is downloaded.

## Missing sensor callback

The simulator review test removes the 0.2 s sample from a 0.4 s, 10 Hz take. All four remaining frames
are reliable. Their capture times are 1000.0, 1000.1, 1000.3 and 1000.4 s. Review must flag only the
200 ms interval and jump to its midpoint. The Mac holds output frames 7 through 17 at 60 Hz.
This fixture runs only in a debug simulator with the UI test's synthetic replay and reset arguments.

## The synthetic face capture

[SyntheticFaceCapture.swift](../../Sources/CompanionFixtures/SyntheticFaceCapture.swift) builds a complete
`.facecapture` in memory. The same code makes it for the macOS tests, the iOS unit tests and the app's replay mode, so
there is no binary file to commit. `SyntheticFaceCapture.make()` gives 10 s at 60 Hz: 601 frames and about 1.7 MB,
under the 2 MiB limit for a fixture. It is deterministic: two calls give the same bytes.

| Signal | Value |
|---|---|
| Timestamps | `1000 + i / 60` seconds |
| Neutral window | 0 to 1.5 s. Everything below is at rest until 1.5 s, then starts from phase zero |
| `jawOpen` | the positive half of a 4 Hz sine |
| `eyeBlinkLeft`, `eyeBlinkRight` | a raised cosine 0.2 s wide every 2.7 s |
| Head | a rest pose of 0.1 rad yaw and −0.05 rad pitch, times a yaw of 0.3 rad × sin(2π × 0.5 Hz × t) |
| Eyes | a new yaw (±0.2 rad) and pitch (±0.12 rad) every 0.8 s from a fixed hash, the same for both eyes |
| Other coefficients | 0 |
| Flags | every frame tracked, camera tracking normal |
| `audio.wav` | 48 kHz mono, a 440 Hz tone at 0.2 of full scale, with a 1 ms click at the start of frames 90, 150, 210, … (one per second after the neutral window) |
| `speech24k.wav` | the 24 kHz copy of the same audio |
| Manifest | a fixed capture id and date, device model `synthetic`, clock source `synthetic` |

The rest pose is not the identity on purpose: the importer has to remove it to recover the yaw sine.

`make(seconds:rate:audio:)` changes the length and the frame rate and leaves out the audio. Tests that need damaged
data (a wrong magic, a bad hash, untracked frames, a backward eye) start from this fixture and change it.

## Replay

`ReplayFaceSource` plays a capture through the same events the live ARKit source sends, at the recorded times or as
fast as possible. The app uses it when launched with `-replaySynthetic`, and offers it on a device that cannot track
faces. The UI tests launch the app this way, so a take in a UI test goes through the real engine, recorder and
library.

Launch arguments the tests use:

| Argument | Effect |
|---|---|
| `-replaySynthetic` | use the synthetic capture instead of the camera |
| `-resetState` | start with temporary captures and a fresh script, settings and pairing list, leaving the normal session untouched |
| `-skipFirstRun` | do not show the introduction |

## The five-minute run

`fiveMinuteReplayStaysUnder150MB` replays the 10 s fixture 30 times end to end, with timestamps that keep rising,
through the recorder. It writes 18,030 frames and 28.8 MB of audio and checks the peak memory footprint of the test
process.
