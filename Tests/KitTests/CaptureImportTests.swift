import Foundation
import Testing
import simd
import FaceRuntime
import CompanionFormat
import CompanionFixtures
@testable import StudioKit

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("capture-import-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func slot(_ name: String) -> Int { Track.names.firstIndex(of: name) ?? -1 }

private func rebuilt(_ capture: FaceCapture, frames: [FaceFrame]) throws -> FaceCapture {
    var studio = capture.studio
    studio.frameCount = frames.count
    studio.durationSeconds = frames[frames.count-1].timestamp - frames[0].timestamp
    studio.neutral.end = min(studio.neutral.end, studio.durationSeconds)
    return try FaceCapture(captureId: SyntheticFaceCapture.captureId, createdAt: Date(timeIntervalSince1970: 0),
                           app: capture.manifest.app, device: capture.manifest.device, clock: capture.manifest.clock,
                           studio: studio, frames: frames, audio: nil, speech: nil)
}

@Test func importedFallbackSpeechAndWordsStayOnTheFaceClock() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("LateMic.facecapture")
    var capture = try SyntheticFaceCapture.make(seconds: 2)
    let start = capture.frames[0].timestamp
    let samples = [Int16](repeating: 9_000, count: 24_000)
    capture.studio.audio = .init(sampleRate: 48_000, channels: 1, firstSampleTime: start + 1.25)
    capture.audio = WAV.encode(samples, sampleRate: 48_000)
    capture.speech = samples.withUnsafeBufferPointer {
        FaceCapture.speechCopy(of: $0, sampleRate: 48_000, firstSampleTime: start + 1.25, from: start, to: start + 2)
    }
    let word = WordTiming(word: "door", start: 1.25, end: 1.75, confidence: 1)
    capture.words = [word]
    try capture.write(to: bundle)
    let imported = try CaptureImport.read(bundle)
    #expect(imported.duration == 2 && imported.words == [word])
    let speech = try #require(imported.speech)
    let wave = try WAV.decode(speech)
    #expect(wave.samples.firstIndex(where: { $0 > 1_000 }) == 30_000)
    let prosody = try Prosody.read(speech, duration: imported.duration)
    try #require(prosody.count == 100)
    #expect(prosody[50].energy == 0 && prosody[70].energy > 0.8 && prosody[95].energy == 0)
}

@Test func importedFixtureMatchesItsSignalAndPassesTheRuntime() throws {
    let capture = try SyntheticFaceCapture.make()
    let (track, report) = try CaptureImport.convert(capture)
    #expect(track.frames.count == 601 && track.durationMicroseconds == 10_000_000 && track.schemaVersion == 1)
    #expect(track.emotion == "neutral" && track.seed == 0 && track.channels == Track.names)
    var worstJaw = 0.0, worstBlink = 0.0, worstYaw = 0.0, worstOther = 0.0, worstGaze = 0.0, worstRest = 0.0
    for (index, row) in track.frames.enumerated() {
        let t = Double(index) / 60
        worstJaw = max(worstJaw, abs(Double(row[slot("jawOpen")]) - SyntheticFaceCapture.jawOpen(at: t)))
        worstBlink = max(worstBlink, abs(Double(row[slot("eyeBlinkLeft")]) - SyntheticFaceCapture.blink(at: t)),
                         abs(Double(row[slot("eyeBlinkRight")]) - SyntheticFaceCapture.blink(at: t)))
        worstYaw = max(worstYaw, abs(Double(row[53]) - SyntheticFaceCapture.yaw(at: t)))
        worstOther = max(worstOther, abs(Double(row[52])), abs(Double(row[54])))
        let gaze = SyntheticFaceCapture.gaze(at: t)
        for eye in [55, 58] {
            worstGaze = max(worstGaze, Double(simd_length(SIMD3(row[eye], row[eye+1], row[eye+2]) - gaze)))
        }
        for other in 0..<52 where ![slot("jawOpen"), slot("eyeBlinkLeft"), slot("eyeBlinkRight")].contains(other) {
            worstRest = max(worstRest, Double(abs(row[other])))
        }
    }
    #expect(worstJaw < 1e-4, "jawOpen differs by \(worstJaw)")
    #expect(worstBlink < 1e-4, "blink differs by \(worstBlink)")
    #expect(worstYaw < 1e-4, "head yaw differs by \(worstYaw) rad")
    #expect(worstOther < 1e-4, "head pitch or roll drifted by \(worstOther) rad")
    #expect(worstGaze < 1e-4, "gaze differs by \(worstGaze)")
    #expect(worstRest == 0)
    print("importedFixture: worst jaw \(worstJaw), blink \(worstBlink), yaw \(worstYaw) rad, pitch/roll \(worstOther) rad, gaze \(worstGaze)")
    #expect(report.capturedFrames == 601 && report.outputFrames == 601 && report.untrackedFrames == 0)
    #expect(report.gaps.isEmpty && report.gazeClamps == 0 && report.coefficientClamps == 0 && report.neutralFrames == 91)
    #expect(abs(report.captureRate - 60) < 1e-9 && report.hasAudio && !report.emotionFromCapture == false)
    #expect(report.lines.contains("Gaps held: 0") && report.lines.contains("Gaze clamps: 0"))
    #expect(report.lines.contains { $0.hasPrefix("Seed: 0.") } && report.lines.contains { $0.hasPrefix("Emotion: neutral (from the capture's prompt)") })

    // The C runtime accepts the bytes and plays them back.
    let bytes = try track.encoded()
    var opened = face_track()
    var pose = [Float](repeating: 0, count: 61)
    let time = 96.0 / 60
    let ok = bytes.withUnsafeBytes { raw -> Bool in
        face_open(&opened, raw.baseAddress, raw.count) != 0 && face_eval(&opened, time, &pose) != 0
    }
    #expect(ok && opened.frames == 601 && opened.fps == 60 && opened.duration_us == 10_000_000)
    #expect(abs(Double(pose[slot("jawOpen")]) - SyntheticFaceCapture.jawOpen(at: time)) < 1e-4)
    #expect(try Track(bytes).frames == track.frames)
}

@Test func resamplesACaptureThatIsNotOnTheSixtyHertzGrid() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 6, rate: 50, audio: false)
    let (track, report) = try CaptureImport.convert(capture)
    #expect(track.frames.count == 361 && abs(report.captureRate - 50) < 1e-9)
    var worst = 0.0
    for (index, row) in track.frames.enumerated() {
        worst = max(worst, abs(Double(row[53]) - SyntheticFaceCapture.yaw(at: Double(index) / 60)))
        let left = SIMD3(row[55], row[56], row[57])
        #expect(abs(simd_length(left) - 1) < 1e-4 && left.z > 0)
    }
    // Linear interpolation of a 0.5 Hz, 0.3 rad sine sampled every 20 ms is within 1.5e-4 rad.
    #expect(worst < 2e-4, "yaw differs by \(worst) rad")
}

@Test func holdsAndReportsGapsLongerThanOneHundredMilliseconds() throws {
    let capture = try SyntheticFaceCapture.make()
    var frames = capture.frames
    for index in 200..<212 { frames[index].flags = FaceFrame.cameraNormalFlag }   // 0.2 s lost
    for index in 300..<303 { frames[index].flags = 0 }                            // 0.05 s lost
    let (track, report) = try CaptureImport.convert(try rebuilt(capture, frames: frames))
    #expect(report.untrackedFrames == 15)
    #expect(report.gaps.count == 1)
    #expect(abs(report.gaps[0].start - 199.0 / 60) < 1e-9 && abs(report.gaps[0].end - 212.0 / 60) < 1e-9)
    #expect(report.lines.contains("Gaps held: 1 (3.317–3.533 s)"))
    for index in 200..<212 { #expect(track.frames[index] == track.frames[199]) }
    #expect(track.frames[212] != track.frames[199])
    // The short loss is bridged by a straight line between its neighbours.
    let before = track.frames[299][53], after = track.frames[303][53]
    #expect(abs(track.frames[301][53] - (before + (after - before) * 0.5)) < 1e-6)
    _ = try track.encoded()
}

@Test func macHoldsTheSameSensorStallShownInPhoneReview() throws {
    var source = try SyntheticFaceCapture.make(seconds: 0.4, rate: 10, audio: false)
    source.frames.remove(at: 2)
    source.studio.neutral.end = 0.1
    let take = try ImportedCapture(rebuilt(source, frames: source.frames))
    #expect(take.report.untrackedFrames == 0 && take.report.droppedFrames == 0)
    #expect(take.report.gaps.count == 1)
    let gap = try #require(take.report.gaps.first)
    #expect(abs(gap.start - 0.1) < 1e-9 && abs(gap.end - 0.3) < 1e-9)
    #expect(take.coverage.held.map(\.frames) == [7...17])
}

@Test func captureClockOriginDoesNotChangeTheHundredMillisecondBoundary() throws {
    var source = try SyntheticFaceCapture.make(seconds: 0.2, audio: false)
    source.studio.neutral.end = 0.1
    let jaw = slot("jawOpen")
    for origin in [0.0, 1_000, 9_000_000.125] {
        var frames = source.frames
        for index in frames.indices {
            frames[index].timestamp = origin + Double(index) / 60
            frames[index].values[jaw] = index == 6 ? 1 : 0
            if !index.isMultiple(of: 6) { frames[index].flags = FaceFrame.cameraNormalFlag }
        }
        let take = try ImportedCapture(rebuilt(source, frames: frames))
        let clip = try take.excerpt(take.fullRange, rejectHolds: true)
        #expect(take.report.neutralFrames == 2 && take.report.gaps.isEmpty)
        #expect(clip.report.directSamples == 3 && clip.report.interpolatedSamples == 10)
        #expect(abs(clip.track.frames[3][jaw] - 0.5) < 0.000001)
        #expect(clip.track.frames[6][jaw] == 1)
        #expect(abs(clip.track.frames[9][jaw] - 0.5) < 0.000001)

        // A real extra microsecond must still trigger a hold, even with a
        // large absolute clock. The first recovered pose is past frame 6.
        frames[6].timestamp += 0.000001
        let late = try ImportedCapture(rebuilt(source, frames: frames))
        #expect(late.report.neutralFrames == 1 && late.report.gaps.count == 1)
        #expect(late.coverage.held.map(\.frames) == [1...6])
        #expect(late.track.frames[6][jaw] == 0 && late.track.frames[7][jaw] > 0.8)
    }
}

@Test func reacquiredFinalExpressionSurvivesCaptureAndRuntimeRounding() throws {
    let source = try SyntheticFaceCapture.make(seconds: 0.2, audio: false)
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let jaw = slot("jawOpen"), blink = slot("eyeBlinkLeft")
    for (index, offset) in [0.0, 0.0000004, -0.0000004].enumerated() {
        var frames = source.frames
        for i in 1..<12 { frames[i].flags = FaceFrame.cameraNormalFlag }
        frames[0].values[jaw] = 0
        frames[12].timestamp += offset
        frames[12].values[jaw] = 1
        frames[12].values[blink] = 0.75
        let bundle = folder.appendingPathComponent("Recovered-\(index).facecapture")
        try rebuilt(source, frames: frames).write(to: bundle)
        let take = try CaptureImport.read(bundle)
        #expect(take.coverage.held.map(\.frames) == [1...11])
        #expect(take.track.frames[11][jaw] == 0 && take.pose(at: take.duration)[jaw] == 1)
        let data = try take.track.encoded()
        var runtime = face_track()
        var pose = [Float](repeating: 0, count: 61)
        let ok = data.withUnsafeBytes { bytes in
            face_open(&runtime, bytes.baseAddress, bytes.count) == 1 && face_eval(&runtime, 0.2, &pose) == 1
        }
        #expect(ok && pose[jaw] == 1 && pose[blink] == 0.75)
    }
}

@Test func capturedSaccadeMatchesAllRuntimeChannelsInsideTheShortFinalInterval() throws {
    let source = try SyntheticFaceCapture.make(seconds:1.017,audio:false)
    var frames = source.frames
    frames[61].timestamp = frames[0].timestamp + 1.005
    for i in 60...61 {
        frames[i].values[slot("jawOpen")] = i == 60 ? 0 : 1
        for base in [68,84] {
            let magnitude: Float = base == 68 ? 0.55 : 0.45
            let yaw = i == 60 ? -magnitude : magnitude
            let rotation = simd_float4x4(simd_quatf(angle:yaw,axis:[0,1,0]))
            for column in 0..<3 {
                for row in 0..<3 { frames[i].values[base+4*column+row] = rotation[column][row] }
            }
        }
    }
    let take = try ImportedCapture(rebuilt(source,frames:frames))
    let data = try take.track.encoded()
    try data.withUnsafeBytes { raw in
        var runtime = face_track()
        try #require(face_open(&runtime,raw.baseAddress,raw.count) == 1)
        for t in [0.0,1.0,1.00125,1.0025,1.00375,take.duration,2.0] {
            var row = [Float](repeating:0,count:61)
            try #require(face_eval(&runtime,t,&row) == 1)
            let native = take.pose(at:t)
            let worst = zip(row,native).map { abs($0-$1) }.max() ?? 1
            #expect(worst < 1e-6)
            for j in [55,58] {
                let eye = SIMD3(native[j],native[j+1],native[j+2])
                #expect(abs(simd_length(eye)-1) < 1e-6)
            }
        }
    }
    #expect(abs(take.pose(at:1.0025)[slot("jawOpen")]-0.5) < 1e-6)
}

@Test func holdsTheEdgesWhenTrackingStartsLateOrEndsEarly() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 4, audio: false)
    var frames = capture.frames
    for index in 0..<30 { frames[index].flags = 0 }
    for index in 221...240 { frames[index].flags = 0 }
    let (track, report) = try CaptureImport.convert(try rebuilt(capture, frames: frames))
    #expect(report.gaps.map { ($0.start * 60).rounded() } == [0, 220] && report.gaps.map { ($0.end * 60).rounded() } == [30, 240])
    #expect(track.frames[0] == track.frames[30] && track.frames[240] == track.frames[220])
    #expect(report.neutralFrames == 61)
}

@Test func clampsBackwardGazeAndOutOfRangeCoefficients() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 3, audio: false)
    var frames = capture.frames
    // A left eye that points backward and to its left, which only bad data can produce.
    frames[100].values[68+8] = 0.6; frames[100].values[68+9] = 0; frames[100].values[68+10] = -0.8
    frames[120].values[24] = 1.0008
    let (track, report) = try CaptureImport.convert(try rebuilt(capture, frames: frames))
    #expect(report.gazeClamps >= 1 && report.coefficientClamps == 1)
    let left = SIMD3(track.frames[100][55], track.frames[100][56], track.frames[100][57])
    #expect(left.z > 0 && left.x > 0.99 && abs(simd_length(left) - 1) < 1e-4)
    #expect(track.frames[120][24] == 1)
    _ = try track.encoded()
}

@Test func removesTheNeutralHeadPoseOnEveryAxis() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 3, audio: false)
    var frames = capture.frames
    let rest = simd_quatf(angle: 0.1, axis: [0, 1, 0]) * simd_quatf(angle: -0.05, axis: [1, 0, 0])
    // After the neutral window: a nod of 0.2 rad, a turn of -0.15 rad and a tilt of 0.1 rad, composed Z · Y · X.
    let turn = simd_quatf(angle: 0.1, axis: [0, 0, 1]) * simd_quatf(angle: -0.15, axis: [0, 1, 0]) * simd_quatf(angle: 0.2, axis: [1, 0, 0])
    for index in 100..<frames.count {
        var head = simd_float4x4(rest * turn)
        head.columns.3 = [0, 0, -0.4, 1]
        for column in 0..<4 { for row in 0..<4 { frames[index].values[52 + column*4 + row] = head[column][row] } }
    }
    let (track, _) = try CaptureImport.convert(try rebuilt(capture, frames: frames))
    #expect(abs(track.frames[150][52] - 0.2) < 1e-5 && abs(track.frames[150][53] + 0.15) < 1e-5 && abs(track.frames[150][54] - 0.1) < 1e-5)
    // The studio's own orientation rebuilds the same rotation from those angles.
    var pose = Pose()
    pose.values = track.frames[150]
    #expect(simd_length(Engine.orientation(pose).vector - turn.vector) < 1e-5)
}

@Test func profileTurnsStayContinuousInCapturePlaybackAndExport() throws {
    var source = try SyntheticFaceCapture.make(seconds: 2, audio: false)
    source.studio.neutral.start = 0.5
    let degree = Float.pi / 180
    for sign: Float in [-1, 1] {
        // A slight pitch and roll make a naïve interpolation through ±90°
        // yaw turn the face upside down halfway between two tracked poses.
        func turn(_ yaw: Float, pitch: Float = -3) -> simd_quatf {
            let x = simd_quatf(angle: pitch * degree, axis: [1,0,0])
            let y = simd_quatf(angle: sign * yaw * degree, axis: [0,1,0])
            let z = simd_quatf(angle: sign * 5 * degree, axis: [0,0,1])
            return z * y * x
        }
        var frames = source.frames
        for i in frames.indices {
            let yaw: Float = i == 0 || i == 101 || i >= 112 ? 91 : i == 103 ? 90 : 89
            let head = (2..<97).contains(i) ? matrix_identity_float4x4 : simd_float4x4(turn(yaw, pitch: i == 1 ? 3 : -3))
            for column in 0..<3 {
                for row in 0..<3 { frames[i].values[52 + column*4 + row] = head[column][row] }
            }
            if i == 100 || (105...111).contains(i) { frames[i].flags = FaceFrame.cameraNormalFlag }
        }
        let take = try ImportedCapture(rebuilt(source, frames: frames))
        #expect(take.report.sampling[100] == .interpolated && take.report.sampling[110] == .held)
        // First two keys precede the neutral window. Starting on the other
        // Euler branch would flip the half-frame between them.
        let first = Engine.orientation(Pose(values: take.pose(at: 0.5 / 60)))
        #expect(abs(simd_dot(first.vector, turn(90, pitch: 0).vector)) > 0.999999)
        var live = LivePose()
        for (i, frame) in frames.enumerated().dropFirst(2) {
            let row = live.apply(sequence: i, frame)
            if i >= 97 && frame.isTracked {
                for slot in 52...54 { #expect(abs(row[slot] - take.track.frames[i][slot]) < 1e-4) }
            }
        }
        live.recenter()
        let reset = live.apply(sequence: frames.count, frames[112])
        #expect(reset[52...54].allSatisfy { abs($0) < 1e-5 })

        let samples: [(Double,Float)] = [(99,89), (100,90), (101,91), (101.5,90), (102,89), (103,90), (110,89), (112,91)]
        let data = try take.track.encoded()
        try data.withUnsafeBytes { raw in
            var runtime = face_track()
            try #require(face_open(&runtime, raw.baseAddress, raw.count) == 1)
            for (tick, yaw) in samples {
                let t = tick / 60
                var row = [Float](repeating: 0, count: 61)
                try #require(face_eval(&runtime, t, &row) == 1)
                for values in [row, take.pose(at: t)] {
                    let actual = Engine.orientation(Pose(values: values))
                    #expect(abs(simd_dot(actual.vector, turn(yaw).vector)) > 0.999999)
                }
            }
        }
        let channels = try animatedChannels(take.track.gltf(), node: 0)
        let q = channels[2]
        for (tick, yaw) in samples where tick.rounded() == tick {
            let i = Int(tick) * 4
            let exported = SIMD4(q[i], q[i+1], q[i+2], q[i+3])
            #expect(abs(simd_dot(exported, turn(yaw).vector)) > 0.999999)
        }
    }
}

@Test func rejectsCapturesThatCannotBecomeATrack() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    var untracked = capture.frames
    for index in untracked.indices { untracked[index].flags = 0 }
    #expect(throws: StudioError.self) { try CaptureImport.convert(try rebuilt(capture, frames: untracked)) }
    var long = Array(capture.frames.prefix(2))
    long[1].timestamp = long[0].timestamp + 601
    do {
        _ = try CaptureImport.convert(try rebuilt(capture, frames: long))
        Issue.record("a 601 s capture was accepted")
    } catch { #expect(error.localizedDescription == "The capture spans 601.000 s. A face track holds more than 0 s and at most 600 s.") }
    var labelled = capture
    labelled.studio.prompt.emotion = nil
    let plain = try CaptureImport.convert(labelled)
    #expect(plain.track.emotion == "neutral" && !plain.report.emotionFromCapture)
    labelled.studio.prompt.emotion = "fear"
    #expect(try CaptureImport.convert(labelled).track.emotion == "fear")
}

@Test func commandImportsDumpsAndLinksACapture() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("incoming/Line.facecapture")
    try FileManager.default.createDirectory(at: bundle.deletingLastPathComponent(), withIntermediateDirectories: true)
    let capture = try SyntheticFaceCapture.make()
    try capture.write(to: bundle)
    let binary = folder.appendingPathComponent("line.facetrack"), json = folder.appendingPathComponent("line.json")
    let output = try CaptureCommand.run(["import-capture", bundle.path, "--out", binary.path])
    #expect(output.contains("Track: 601 frames at 60 Hz, 10.000 s") && output.hasSuffix("Wrote 601 frames to line.facetrack."))
    #expect(try Engine.run(["inspect", binary.path]) == "FTRK v1 · 601 frames at 60 Hz · 10000000 µs · 52 shapes · neutral · seed 0")
    _ = try CaptureCommand.run(["import-capture", bundle.path, "--out", json.path])
    let decoded = try JSONDecoder().decode(Track.self, from: Data(contentsOf: json))
    #expect(try decoded.encoded() == Data(contentsOf: binary))
    // The existing convert command accepts the result, so every export path is open to a capture.
    let table = folder.appendingPathComponent("line.csv")
    #expect(try Engine.run(["convert", binary.path, "--out", table.path]) == "Wrote 601 frames to line.csv.")
    #expect(throws: StudioError.self) { try CaptureCommand.run(["import-capture", bundle.path, "--out", folder.appendingPathComponent("x.txt").path]) }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["import-capture", bundle.path]) }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["import-capture", folder.appendingPathComponent("Missing.facecapture").path, "--out", json.path]) }

    let dump = try CaptureCommand.run(["capture-dump", bundle.path, "--frames", "2"])
    #expect(dump.contains("frames.bin: FCAP v1 · 601 frames · 103 floats per frame"))
    #expect(dump.contains("frame 1  t=1000.016667 (+0.016667)  tracked=1 camera=1") && dump.contains("… 599 more frames (use --frames N)"))
    #expect(dump.contains("prompt [en] Hold the door."))

    // Linking needs a project with history, and leaves nothing behind when it is refused.
    let project = folder.appendingPathComponent("Scene.faceproject")
    try Project().encoded().write(to: project)
    let linked = folder.appendingPathComponent("linked.facetrack")
    #expect(throws: (any Error).self) { try CaptureCommand.run(["import-capture", bundle.path, "--out", linked.path, "--project", project.path]) }
    #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("captures/Line.facecapture").path))
    #expect(!FileManager.default.fileExists(atPath: linked.path))
    _ = try HistoryCommand.run(["init", project.path], tool: Studio.cli, extensions: [Studio.projectExtension]) { bytes, _ in _ = try Project.read(bytes) }
    try Data("personal notes".utf8).write(to: bundle.appendingPathComponent("notes.txt"))
    let report = try CaptureCommand.run(["import-capture", bundle.path, "--out", linked.path, "--project", project.path])
    #expect(report.contains("Linked in Scene.faceproject as capture-5f4c41500000: captures/Line.facecapture"))
    let copy = folder.appendingPathComponent("captures/Line.facecapture")
    #expect(try FaceCapture.read(copy) == capture)
    #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("notes.txt").path))
    let verify = try HistoryCommand.run(["verify", project.path], tool: Studio.cli, extensions: [Studio.projectExtension]) { bytes, _ in _ = try Project.read(bytes) }
    let object = try #require(try JSONSerialization.jsonObject(with: Data(verify.utf8)) as? [String: Any])
    let references = try #require(object["references"] as? [[String: String]])
    let manifest = try Data(contentsOf: copy.appendingPathComponent("manifest.json"))
    #expect(references == [["kind": "capture", "role": "capture-5f4c41500000", "path": "captures/Line.facecapture",
                            "sha256": CaptureBundle.sha256(manifest), "status": "current"]])
    // Importing the same capture again keeps one reference and one copy.
    _ = try CaptureCommand.run(["import-capture", bundle.path, "--out", folder.appendingPathComponent("again.facetrack").path, "--project", project.path])
    let again = try HistoryCommand.run(["list", project.path], tool: Studio.cli, extensions: [Studio.projectExtension]) { bytes, _ in _ = try Project.read(bytes) }
    let listed = try #require(try JSONSerialization.jsonObject(with: Data(again.utf8)) as? [String: Any])
    #expect((listed["references"] as? [[String: String]])?.map { $0["role"] } == ["capture-5f4c41500000"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("captures").path) == ["Line.facecapture"])
    // Identical manifest bytes alone do not prove the linked recording is intact.
    try Data([0]).write(to: copy.appendingPathComponent(FaceCapture.framesFile))
    let rejected = folder.appendingPathComponent("rejected.facetrack")
    #expect(throws: StudioError.self) {
        try CaptureCommand.run(["import-capture", bundle.path, "--out", rejected.path, "--project", project.path])
    }
    #expect(!FileManager.default.fileExists(atPath: rejected.path))
    #expect(try FaceCapture.read(bundle) == capture)
}

@Test func linkedCapturesKeepDistinctReferencesWhenIDPrefixesMatch() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = folder.appendingPathComponent("Clip.faceproject")
    var history = try HistoryTimeline(data: Project().encoded(), tool: Studio.cli)
    history.enable()
    try history.encoded().write(to: project)
    var take = try SyntheticFaceCapture.make(seconds: 2)
    let a = folder.appendingPathComponent("A.facecapture")
    let b = folder.appendingPathComponent("B.facecapture")
    take.manifest.captureId = "11111111-2222-4333-8444-555555555555"
    try take.write(to: a)
    take.manifest.captureId = "11111111-2222-4333-8444-666666666666"
    try take.write(to: b)
    let first = try CaptureLink.attach(bundle: a, toProject: project)
    let second = try CaptureLink.attach(bundle: b, toProject: project)
    #expect(first.role == "capture-111111112222")
    #expect(second.role == "capture-" + take.manifest.captureId.lowercased())
    let after = try Data(contentsOf: project)
    #expect(try CaptureLink.attach(bundle: b, toProject: project) == second)
    #expect(try Data(contentsOf: project) == after)
    var saved = try HistoryTimeline(data: after, tool: Studio.cli)
    #expect(saved.references == [first, second] && saved.cursor == 2)
    #expect(saved.references.allSatisfy { $0.status(relativeTo: project) == "current" })
    try saved.undo()
    #expect(saved.references == [first])
    try saved.redo()
    #expect(saved.references == [first, second])
}

@Test func capturedRigPreviewAndDirectExportMatchTheTrack() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let bundle = folder.appendingPathComponent("Take.facecapture")
    let input = try SyntheticFaceCapture.make(seconds:3,audio:false)
    try input.write(to:bundle)
    let imported = try CaptureImport.read(bundle)
    let binary = folder.appendingPathComponent("Take.facetrack")
    try imported.write(to:binary)
    let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples")
    for name in ["RigGrid","Sorrel"] {
        let source = examples.appendingPathComponent(name+".gltf")
        let rig = try FaceRig(contentsOf:source)
        let direct = folder.appendingPathComponent(name+"-direct.gltf")
        let staged = folder.appendingPathComponent(name+"-staged.gltf")
        let app = folder.appendingPathComponent(name+"-viewer.gltf")
        let args = ["import-capture",bundle.path,"--rig",source.path,"--out",direct.path]
        let response = try CaptureCommand.run(args)
        #expect(response.contains("Mapped 52 channels and head rotation"))
        _ = try Engine.run(["convert",binary.path,"--rig",source.path,"--out",staged.path])
        try imported.write(rig:rig,to:app)
        let data = try Data(contentsOf:direct)
        #expect(try data == Data(contentsOf:staged))
        #expect(try data == Data(contentsOf:app))
        let channels = try animatedChannels(data,node:rig.summary.node)
        let count = rig.summary.targetNames.count
        #expect(channels.map(\.count) == [imported.frameCount,imported.frameCount*count,imported.frameCount*4])
        var largestDifference: Float = 0
        for i in 0..<imported.frameCount {
            let row = imported.track.frames[i]
            for (key,slot) in rig.summary.slots.enumerated() {
                largestDifference = max(largestDifference,abs(channels[1][count*i+slot]-row[key]))
            }
            let expected = rig.clipRotation(Pose(values:row)).vector
            let q = SIMD4<Float>(Array(channels[2][4*i..<(4*i+4)]))
            #expect(abs(1-abs(simd_dot(q,expected))) < 1e-5)
        }
        #expect(largestDifference == 0)
        for fraction in [0.0,0.61,1.0] {
            let preview = try imported.preview(rig:rig,time:fraction)
            let points = try rig.mesh(Pose(values:imported.pose(at:fraction*imported.duration)))
            #expect(preview.duration == imported.duration)
            #expect(preview.mesh.vertices.map(\.position) == points.vertices.map(\.position))
        }
        #expect(throws:StudioError.self) { try CaptureCommand.run(args) }
        #expect(try Data(contentsOf:direct) == data)
    }
    #expect(try FaceCapture.read(bundle) == input)
}

@Test func captureExportsRejectUnsafeDestinationsAndInvalidRigOptions() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let bundle = folder.appendingPathComponent("Take.facecapture")
    let input = try SyntheticFaceCapture.make(seconds:2,audio:false)
    try input.write(to:bundle)
    let args = ["import-capture",bundle.path,"--out"]
    let inside = bundle.appendingPathComponent("output.json")
    let other = folder.appendingPathComponent("no.csv")
    #expect(throws:StudioError.self) { try CaptureCommand.run(args+[inside.path]) }
    #expect(throws:StudioError.self) { try CaptureCommand.run(args+[bundle.appendingPathComponent("manifest.json").path]) }
    #expect(throws:StudioError.self) { try CaptureCommand.run(args+[other.path,"--rig","missing.glb"]) }
    #expect(!FileManager.default.fileExists(atPath:inside.path))
    #expect(!FileManager.default.fileExists(atPath:other.path))
    let imported = try CaptureImport.read(bundle)
    for suffix in ["csv","gltf","glb"] {
        let cli = folder.appendingPathComponent("direct."+suffix)
        let app = folder.appendingPathComponent("viewer."+suffix)
        _ = try CaptureCommand.run(args+[cli.path])
        try imported.write(to:app)
        #expect(try Data(contentsOf:cli) == Data(contentsOf:app))
    }
    #expect(try FaceCapture.read(bundle) == input)
}

@Test func captureExportsProtectTimingFilesAndOriginalBundlesAcrossEntryPoints() throws {
    let folder = try scratch()
    let fm = FileManager.default
    defer { try? fm.removeItem(at:folder) }
    let bundle = folder.appendingPathComponent("Scene.2.facecapture")
    let other = folder.appendingPathComponent("Other.facecapture")
    let capture = try SyntheticFaceCapture.make(seconds:2,audio:false)
    try capture.write(to:bundle)
    try capture.write(to:other)
    let take = try CaptureImport.read(bundle)
    let excerpt = try take.excerpt(2...10)
    for name in ["Scene.2.json","Scene.2.speech-info.json","Other.json","Other.speech-info.json"] {
        let output = folder.appendingPathComponent(name)
        #expect(throws:StudioError.self) { try take.write(to:output) }
        #expect(throws:StudioError.self) { try excerpt.write(to:output) }
        #expect(throws:StudioError.self) {
            try CaptureCommand.run(["import-capture",bundle.path,"--out",output.path])
        }
        #expect(!fm.fileExists(atPath:output.path))
    }
    let manifest = bundle.appendingPathComponent("manifest.json")
    let original = try Data(contentsOf:manifest)
    #expect(throws:StudioError.self) { try CaptureImport.write(bundle:bundle,to:manifest) }
    #expect(try Data(contentsOf:manifest) == original)
    let alias = folder.appendingPathComponent("Alias")
    try fm.createSymbolicLink(at:alias,withDestinationURL:other)
    let inside = alias.appendingPathComponent("Unlisted.glb")
    #expect(throws:StudioError.self) { try excerpt.write(to:inside) }
    #expect(!fm.fileExists(atPath:inside.path))
    let exported = folder.appendingPathComponent("Scene.2-track.json")
    try CaptureImport.write(bundle:bundle,to:exported)
    let bytes = try Data(contentsOf:exported)
    #expect(try JSONDecoder().decode(Track.self,from:bytes).encoded() == take.track.encoded())
    #expect(throws:StudioError.self) { try take.write(to:exported) }
    #expect(try Data(contentsOf:exported) == bytes)
    #expect(try FaceCapture.read(bundle) == capture)
}

@Test func captureSetRecognizesPriorTrackExportsWithoutHidingInvalidTiming() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at:folder) }
    let bundle = folder.appendingPathComponent("Line.2.facecapture")
    try SyntheticFaceCapture.make(seconds:2,audio:false).write(to:bundle)
    let fallback = folder.appendingPathComponent("Line.2.json")
    let explicit = folder.appendingPathComponent("Line.2.speech-info.json")
    let track = try CaptureImport.read(bundle).track
    let animation = try JSONEncoder().encode(track)
    try animation.write(to:fallback)
    let recovered = try CaptureSet.list(folder,relativeTo:folder)
    #expect(recovered.skipped.isEmpty && recovered.takes.count == 1)
    #expect(recovered.takes.first?.speechInfo == nil)
    #expect(try Data(contentsOf:fallback) == animation)

    // An invalid serialized track must not get a free pass as a prior export.
    var invalid = try #require(JSONSerialization.jsonObject(with:animation) as? [String:Any])
    invalid["framesPerSecond"] = 30
    try JSONSerialization.data(withJSONObject:invalid).write(to:fallback)
    #expect(try CaptureSet.list(folder,relativeTo:folder).skipped.count == 1)
    let timing = try JSONEncoder().encode(Speech.demo)
    try timing.write(to:fallback)
    #expect(try CaptureSet.list(folder,relativeTo:folder).takes.first?.speechInfo == "Line.2.json")
    try animation.write(to:explicit)
    #expect(try CaptureSet.list(folder,relativeTo:folder).skipped.count == 1)
    try timing.write(to:explicit)
    #expect(try CaptureSet.list(folder,relativeTo:folder).takes.first?.speechInfo == "Line.2.speech-info.json")
}

@Test func importedCaptureFeedsThePreviewAndTheStudioAcceptsItsSpeech() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("Line.facecapture")
    try SyntheticFaceCapture.make().write(to: bundle)
    let imported = try CaptureImport.read(bundle)
    #expect(imported.frameCount == 601 && imported.duration == 10 && imported.words.isEmpty)
    let time = 96.0 / 60
    #expect(abs(Double(imported.pose(at: time)[slot("jawOpen")]) - SyntheticFaceCapture.jawOpen(at: time)) < 1e-4)
    #expect(imported.pose(at: -1) == imported.pose(at: 0) && imported.pose(at: 99) == imported.pose(at: 10))
    let curve = imported.curve("jawOpen")
    #expect(curve.count == 360 && (curve.max() ?? 0) > 0.9 && curve[0] == 0)
    let excerpt = imported.curve("jawOpen",points:97,through:time)
    #expect(excerpt.count == 97 && excerpt.last == imported.pose(at:time)[slot("jawOpen")])
    #expect(imported.curve("jawOpen",through:12) == curve)
    #expect(imported.curve("jawOpen",through:0).isEmpty)
    let preview = imported.preview(time: 0.5)
    #expect(preview.mesh.vertices.count > 300 && preview.duration == 10)
    // The 24 kHz copy is the WAV form the studio takes with a line: mono PCM16 within 40 ms of the timing.
    let prosody = try Prosody.read(try #require(imported.speech), duration: imported.duration)
    #expect(!prosody.isEmpty)
    // A damaged bundle is refused whole, with the format's own message.
    var audio = try Data(contentsOf: bundle.appendingPathComponent("audio.wav"))
    audio[100] ^= 0xFF
    try audio.write(to: bundle.appendingPathComponent("audio.wav"))
    do {
        _ = try CaptureImport.read(bundle)
        Issue.record("a damaged capture was imported")
    } catch { #expect(error.localizedDescription == "SHA-256 mismatch for audio.wav: the file does not match the manifest.") }
}
