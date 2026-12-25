# Device checks

These checks need an iPhone and a person. None has been run. Each starts **Unverified**. Change a row to **Pass** or
**Fail** only after doing the check on a device, and write the date, the iPhone model and the iOS version beside it.

Everything that can be checked without hardware is covered by the automated tests, which run on synthetic data (see
[FIXTURES.md](FIXTURES.md)). No automated test stands in for a row below.

## Before the first check

1. Open `iOS/FaceCapture.xcodeproj`, choose your own team for the FaceCapture target and run it on the iPhone.
2. Allow the camera, the microphone and speech recognition when asked.

## P0-3 Live capture

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 1 | Open Capture and bring your face into the ring at 30 to 60 cm | The ring turns solid, the badge reads "Tracking good", the bars move with your face | Unverified | |
| 2 | Record a 60 s take | The saved line reports about 3,600 frames and 0 dropped. `face-animation capture-dump` shows `video 60 fps` | Unverified | |
| 3 | Check the manifest of that take | `clock.audio` is `ARSession.audioSampleBuffer`, or `AVAudioEngine.hostTime` if the fallback ran. `device.model` is a model identifier. `device.capabilities` matches the phone | Unverified | |
| 4 | Listen for the beep after the 1.5 s countdown | One beep is heard and is visible in `audio.wav` near 1.5 s | Unverified | |
| 5 | Wink your left eye only, then import the take | `eyeBlinkLeft` rises and `eyeBlinkRight` stays low | Unverified | |
| 6 | Nod (chin down), then import | `headX` moves in one direction for the whole nod. Write down the sign | Unverified | |
| 7 | Turn your head to your own left, then import | `headY` is positive, and the studio's preview face turns to its own left | Unverified | |
| 8 | Tilt your head toward your own left shoulder, then import | Write down the sign of `headZ`, and whether the preview face tilts the same way | Unverified | |
| 9 | Clap once in view of the camera, then compare in the studio | The audio click and the hands meeting are within one frame (17 ms) | Unverified | |
| 9a | On a take whose manifest names `AVAudioEngine.hostTime` and whose microphone started late, compare a clap and a spoken word in phone review and Mac playback | The clap lands on the same face frame within 17 ms. The start of `speech24k.wav` includes the microphone delay as silence, and any word timing uses the first face frame as zero | Unverified | |
| 10 | Record on an iPhone without TrueDepth, if one is to hand | The take records, `capabilities` has no `truedepth`, and jaw and lips track noticeably or not: write down which | Unverified | |
| 11 | Lock the iPhone, then connect it to a Mac and browse the app's Documents | The captures cannot be read while the phone is locked | Unverified | |
| 12 | Save a take, tap Retake and stop during the countdown | The original still plays in the Library with the same audio and take number | Unverified | |
| 13 | Retake again, wait for the beep, read a line and stop | Only the new recording remains for that take number. Import it on Mac and check the voice and facial motion | Unverified | |
| 14 | During a retake, open Script, try editing or selecting a different line, then return to Capture | The script stays locked through saving. Capture keeps the same line, language and emotion. Editing works again after saving or cancelling. | Unverified | |

## Saved take review

| Check | Expected result | Status |
|---|---|---|
| In Library, review the 60 s take, skip neutral, scrub and play with a wired headset. | The playhead follows the recorded time, including dropped frames. The jaw and the voice stay aligned. | Unverified |
| Step across a period of lost tracking. Mute, lock the phone, unlock, then dismiss review. | The issue button finds the first affected frame. Only the preview mutes. Backgrounding stops playback and playback stays stopped. | Unverified |
| Review a take with tracking lost for more than 100 ms. Tap Next gap during playback and transfer the take to Mac. | Audio pauses. The playhead lands inside the orange interval. The Mac import report lists the same gap. | Unverified |
| In Files, add a text note to a saved package, send it, then try deleting it on the phone. | The Mac gets a playable take without the note. Deletion is refused until the note is moved. | Unverified |

## P0-1 and P0-4 Hand-off by Files and AirDrop

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 12 | In Library, tap Send and AirDrop a take to the Mac | One item named `….facecapture` arrives in Downloads, and it is a package, not a folder of loose files | Unverified | |
| 13 | Double-click it on the Mac | Face Animation Studio opens it and shows the import report and the moving face | Unverified | |
| 14 | Send the same take with Save to Files, then copy it by cable | The bundle imports with `face-animation import-capture` | Unverified | |

## Recovery on a phone

| Check | Expected result | Status |
|---|---|---|
| Record a second take, then terminate the app while on-device recognition is running after Stop. Reopen Library. | The original remains playable. The second take appears under Interrupted saves. | Unverified |
| Recover the interrupted take, then send it to the Mac. | The Mac reads the original frame count and audio. An interrupted recognition pass may omit words. The first take remains available. | Unverified |
| During a reading, interrupt camera access, then return to Face Capture. | The partial take stops at the interruption. Review and Mac import show no extra gap or resumed audio. Word timing is skipped for this save. Restart returns to preview without starting another take. | Unverified |
| Lock the iPhone during a retake, wait until protected files become unavailable, then unlock and return to Face Capture. | The partial retake saves once after unlock. Library contains the intact original and the partial recording through the interruption. | Unverified |
| Interrupt the camera while reading a retake, then repeat during the countdown. | The original stays playable in both cases. The interrupted reading is a separate take in Library. The cancelled countdown adds no take. | Unverified |
| Switch to Library immediately after Stop. | Saving completes once and releases the camera. No duplicate or missing take appears. | Unverified |
| With a saved take and a pending recovery, select Delete saved captures in Settings. | Only reviewed saved takes are removed. The unfinished save stays available in Library. | Unverified |

## P1-1 Word timings

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 15 | Read an English line and open `words.json` | Each word has times that match the waveform | Unverified | |
| 16 | Read a Japanese line and open `words.json` | Each word or phrase has times that match the waveform | Unverified | |
| 17 | Turn on Airplane Mode and record a line | `words.json` is still written: recognition did not need the network | Unverified | |

## P1-2 Compare in the studio

In the studio open the line, choose Speech > Reference Capture… and pick the take. The Reference lane shows the
capture under the bake, with the offset and the error for each group. Speech > Play the Capture's Audio plays the take's
own sound. `face-animation compare-capture <bundle> --speech <line.speech-info.json>` prints the same numbers.

Play five real lines side by side with the bake of the same line. This is the first perceptual review the studio has
had. Write one line of opinion for each.

| # | Line | Offset reported | Opinion | Result |
|---|---|---|---|---|
| 18 | | | | Unverified |
| 19 | | | | Unverified |
| 20 | | | | Unverified |
| 21 | | | | Unverified |
| 22 | | | | Unverified |

## P1-3 Local link

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 23 | On the Mac choose File > Pair iPhone. On the phone choose Macs > Scan Pairing Code and scan it | The Mac appears under Paired Macs. iOS asks once for local network access | Unverified | |
| 24 | Within five minutes, in Library tap Send to Mac on a real take | The Mac shows one approval sheet naming the capture and its size. After Accept the take opens in the studio, and the bundle is in `~/Library/Application Support/Face Animation Studio/Captures/`. Link to Project… copies it to a project's `captures/` folder | Unverified | |
| 25 | Scan a new code, send a take and choose Decline on the Mac | The phone reports the refusal. Nothing is saved on the Mac | Unverified | |
| 26 | Revoke the Mac in Macs (swipe), then look at Library | Send to Mac is no longer offered | Unverified | |
| 27 | Let a pairing code pass 5 minutes, then scan it | Pairing is refused with "The pairing code has expired" | Unverified | |
| 27a | Scan a code, send a take, then look at Library again | Send to Mac is gone until a new code is scanned: a code allows one transfer | Unverified | |

## P2-1 Live preview

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 28 | Scan a new code, tap Start Live Preview in Macs, allow it on the Mac, then open Capture | The face in the Mac's Pair iPhone window follows yours | Unverified | |
| 29 | Read the round trip the Macs screen shows after a minute | Write down the median in milliseconds | Unverified | |

## P2-3 Continue on Mac

| # | Check | Expected | Result | Notes |
|---|---|---|---|---|
| 30 | With both apps signed by the same team on the same Apple Account, turn on Continue on Mac in Settings and open Library | The Mac offers Face Animation Studio in the Dock. Choosing it opens Pair iPhone with a note naming the line. The take itself still goes over the link with approval | Unverified | |
