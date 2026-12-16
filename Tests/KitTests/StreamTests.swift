import Foundation
import Testing
@testable import StudioKit

private struct Random {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() * Double(items.count))] }
}

/// A contiguous seeded line with stresses, contacts and pauses on both sides of the 150 ms blink rule.
private func syntheticLine(seed: UInt64, segments: Int) -> Speech {
    let inventory: [(String, String)] = [
        ("P","PP"), ("B","PP"), ("M","PP"), ("F","FF"), ("V","FF"), ("AA","aa"), ("IY","ih"), ("OW","oh"),
        ("UW","ou"), ("EH","E"), ("T","DD"), ("K","kk"), ("S","SS"), ("R","RR"), ("TH","TH"), ("CH","CH"), ("Y","Y")
    ]
    var random = Random(state: seed)
    var phones = [Phoneme](), mouth = [Segment](), t = 0
    for _ in 0..<segments {
        let pause = random.next() < 0.12
        let (phone, viseme) = pause ? ("sil","sil") : random.pick(inventory)
        let length = pause ? 60_000 + Int(random.next() * 540_000) : 16_667 + Int(random.next() * 200_000)
        let a = Double(t)/1e6, b = Double(t + length)/1e6
        let stress = random.pick(["primary","secondary","unstressed","unstressed"])
        phones.append(Phoneme(phoneme: phone, start: a, end: b, stress: stress, source: phone))
        mouth.append(Segment(viseme: viseme, start: a, end: b, weight: 0.4 + 0.6 * random.next()))
        t += length
    }
    return Speech(duration: Double(t)/1e6, visemes: mouth, phonemeTrack: phones)
}

/// Stream a whole line in chunks of whole segments. Returns the frames and the largest wait.
private func streamed(_ line: Speech, project: Project, chunk: (Int) -> Int,
                      check: (_ through: Double, _ batch: [FaceStream.Frame], _ stream: FaceStream) -> Void = { _,_,_ in })
throws -> [FaceStream.Frame] {
    var stream = FaceStream(project: project)
    var frames = [FaceStream.Frame](), i = 0, index = 0
    while i < line.visemes.count {
        let j = min(line.visemes.count, i + max(1, chunk(index)))
        let part = Speech(duration: line.duration, visemes: Array(line.visemes[i..<j]),
                          phonemeTrack: Array(line.phonemeTrack[i..<j]), prosody: i == 0 ? line.prosody : nil)
        let final = j == line.visemes.count
        let through = final ? line.duration : line.visemes[j-1].end
        let batch = try stream.append(info: JSONEncoder().encode(part), through: through, final: final)
        check(through, batch, stream)
        frames += batch
        i = j
        index += 1
    }
    #expect(stream.finished)
    return frames
}

private func expectEqual(_ frames: [FaceStream.Frame], _ project: Project, _ line: Speech, _ label: String) throws {
    var p = project
    p.input = try JSONEncoder().encode(line)
    let expected = try Track(Performer(p))
    #expect(frames.count == expected.frames.count, "\(label) frame count")
    #expect(frames.map(\.seconds) == expected.frames.indices.map { expected.time($0) }, "\(label) times")
    let different = frames.indices.first { $0 < expected.frames.count && frames[$0].values != expected.frames[$0] }
    #expect(different == nil, "\(label) first differs at frame \(different ?? -1)")
}

private func variants() -> [(String, Project)] {
    var plain = Project()
    plain["emotion"] = 3
    var busy = Project()
    busy["seed"] = 4711
    busy["blink"] = 55
    busy["emotion"] = 6
    busy.poseEdits = ["aa": ["jawOpen": 0.4, "mouthPucker": 0.3]]
    var reactive = Project()
    reactive["blink"] = 40
    reactive.reactionCues = [
        .init(.startle, time: 0.4, intensity: 1), .init(.fear, time: 1.0, intensity: 1),
        .init(.painHit, time: 3.2, intensity: 0.7), .init(.exhaustion, time: 5, intensity: 0.6),
        .init(.fear, time: 9.5, intensity: 0.3), .init(.exertion, time: 11, intensity: 1),
        .init(.fear, time: 14, intensity: 0), .init(.exhaustion, time: 15, intensity: 0)
    ]
    var gazing = Project()
    gazing.gazeTargets = GazeSnapshot.demo + [
        GazeSnapshot(time: 4, targets: [.init(id: 3, position: [0.4,0.1,1.5], velocity: [-0.2,0,0]),
                                        .init(id: 4, position: [-1,0.3,3], salience: 0.4)]),
        GazeSnapshot(time: 9, targets: [])
    ]
    gazing.reactionCues = reactive.reactionCues
    // The first cue that counts arrives long after the stream has started releasing samples.
    var late = Project()
    late["blink"] = 50
    late.reactionCues = [.init(.pain, time: 0.5, intensity: 0), .init(.fear, time: 8, intensity: 0.9),
                         .init(.startle, time: 12.25, intensity: 1)]
    var released = Project()
    released.reactionCues = [.init(.fear, time: 2, intensity: 0), .init(.exhaustion, time: 6, intensity: 0)]
    return [("plain", plain), ("busy", busy), ("reactive", reactive), ("gazing", gazing), ("late", late),
            ("released", released)]
}

@Test func streamedSyntheticLinesEqualOfflineAcrossChunkBoundaries() throws {
    var compared = 0, appends = 0, holdBack = 0.0, longest = 0.0
    for seed in 1...6 as ClosedRange<UInt64> {
        let line = syntheticLine(seed: seed &* 7919, segments: 150)
        for (name, project) in variants() {
            var random = Random(state: seed &+ 99)
            let sizes: [(String, (Int) -> Int)] = [
                ("single", { _ in 1 }), ("random", { _ in 1 + Int(random.next() * 9) }), ("whole", { _ in 10_000 })
            ]
            for (size, rule) in sizes {
                var previous = 0.0
                let frames = try streamed(line, project: project, chunk: rule) { through, batch, stream in
                    let span = through - previous
                    previous = through
                    longest = max(longest, span)
                    guard !stream.finished else { return }
                    // Nothing is released early and nothing releasable is kept.
                    #expect(batch.allSatisfy { $0.seconds + FaceStream.lookAhead < through })
                    #expect(batch.allSatisfy { through - $0.seconds <= FaceStream.lookAhead + span + 1.0/60 })
                    if let newest = stream.newest {
                        #expect(through - newest <= FaceStream.latencyBound + 1e-9)
                        #expect(newest + 1.0/60 + FaceStream.lookAhead >= through - 1e-9)
                        holdBack = max(holdBack, through - newest)
                    } else { #expect(through <= FaceStream.lookAhead) }
                    #expect(stream.through == through)
                    appends += 1
                }
                try expectEqual(frames, project, line, "seed \(seed) \(name) \(size)")
                compared += frames.count
            }
        }
    }
    print("Streamed and offline frames compared: \(compared) over \(appends) appends, largest hold-back "
          + String(format: "%.3f ms, longest chunk %.0f ms", holdBack * 1000, longest * 1000))
    #expect(FaceStream.latencyBound == 0.120 + 1.0/60)
    #expect(holdBack <= FaceStream.latencyBound + 1e-9 && holdBack > FaceStream.lookAhead)
}

@Test func precomputedProsodyUsesTheLineClockAcrossChunkBoundaries() throws {
    var line = syntheticLine(seed: 18, segments: 32)
    let project = variants()[3].1
    let lexical = try streamed(line, project: project, chunk: { _ in 1 })
    line.prosody = (0..<Int(ceil(line.duration * 50))).map {
        Prosody(energy: Float($0 % 7) / 6, pitchHz: $0.isMultiple(of: 3) ? 210 : 0)
    }
    let frames = try streamed(line, project: project, chunk: { $0 % 4 + 1 })
    #expect(frames != lexical)
    try expectEqual(frames, project, line, "50 Hz features")
    for span in [0.005, 0.13, 0.51, 60] {
        let profile = try FaceStream.profile(line: JSONEncoder().encode(line), project: project, chunk: span)
        #expect(profile.matchesOffline)
        #expect(profile.largestHoldBack <= FaceStream.latencyBound + 1e-9)
    }
}

@Test func streamingRejectsLateAndInvalidProsodyWithoutConsumingTiming() throws {
    var stream = FaceStream()
    func payload(_ energy: Float) throws -> Data {
        try JSONEncoder().encode(Speech(duration: 1, visemes: [], phonemeTrack: [],
                                        prosody: [Prosody(energy: energy, pitchHz: 200)]))
    }
    #expect(throws: StudioError.self) { try stream.append(info: payload(2), through: 0.3) }
    #expect(stream.through == 0)
    let first = try stream.append(info: payload(0.7), through: 0.3)
    #expect(throws: StudioError.self) { try stream.append(info: payload(0), through: 1, final: true) }
    #expect(stream.through == 0.3 && !stream.finished)
    let last = try stream.append(info: Data(#"{"visemes":[],"phonemeTrack":[]}"#.utf8), through: 1, final: true)
    try expectEqual(first + last, Project(), JSONDecoder().decode(Speech.self, from: payload(0.7)), "retry")
}

@Test func rejectedChunkLeavesTheStreamUsable() throws {
    let line = syntheticLine(seed: 31, segments: 40)
    var project = Project()
    project.reactionCues = [.init(.fear, time: 0.3, intensity: 1)]
    var stream = FaceStream(project: project)
    var frames = [FaceStream.Frame]()
    for i in line.visemes.indices {
        let good = Speech(duration: 1, visemes: [line.visemes[i]], phonemeTrack: [line.phonemeTrack[i]])
        let v = line.visemes[i]
        let wrongToken = Speech(duration: 1, visemes: [Segment(viseme: "zz", start: v.start, end: v.end, weight: 1)], phonemeTrack: [])
        let outside = Speech(duration: 1, visemes: [Segment(viseme: "aa", start: v.start, end: v.end + 1, weight: 1)], phonemeTrack: [])
        let final = i == line.visemes.count - 1
        #expect(throws: StudioError.self) { try stream.append(info: JSONEncoder().encode(wrongToken), through: v.end, final: final) }
        #expect(throws: StudioError.self) { try stream.append(info: JSONEncoder().encode(outside), through: v.end, final: final) }
        #expect(throws: (any Error).self) { try stream.append(info: Data("{".utf8), through: v.end, final: final) }
        frames += try stream.append(info: JSONEncoder().encode(good), through: v.end, final: final)
    }
    try expectEqual(frames, project, line, "after rejected chunks")
    #expect(throws: StudioError.self) { try stream.append(info: Data("{}".utf8), through: line.duration + 1) }
    var invalid = Project()
    invalid["blink"] = 99
    var refused = FaceStream(project: invalid)
    #expect(throws: StudioError.self) {
        try refused.append(info: Data(#"{"visemes":[],"phonemeTrack":[]}"#.utf8), through: 1)
    }
}

@Test func streamedKanaLineEqualsOfflineAndProfilesWithinBounds() throws {
    let data = try KanaTiming.line(kana: "こんにちわ、みな'さん。いっぱい たべましょ'う。さんぽにいきませんか", timing: .mora(0.11),
                                   lead: 0.15, tail: 0.3)
    let line = try JSONDecoder().decode(Speech.self, from: data)
    var project = Project()
    project.language = "ja"
    project["emotion"] = 1
    project.reactionCues = ReactionCue.demo
    let frames = try streamed(line, project: project, chunk: { $0 % 3 + 1 })
    try expectEqual(frames, project, line, "kana")
    for chunk in [0.02, 0.1, 0.5, 60] {
        let profile = try FaceStream.profile(line: data, project: project, chunk: chunk)
        #expect(profile.matchesOffline && profile.frames == frames.count)
        #expect(profile.largestHoldBack <= FaceStream.latencyBound + 1e-9)
        #expect(profile.largestWait <= FaceStream.lookAhead + profile.longestChunk + 1e-9)
        #expect(profile.longestChunk >= min(chunk, line.duration) - 1e-9)
        #expect(profile.medianAppend <= profile.slowestAppend)
    }
    #expect(try FaceStream.profile(line: data, chunk: 60).chunks == 1)
    #expect(throws: StudioError.self) { try FaceStream.profile(line: data, chunk: 0) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let fixture = root.appendingPathComponent("Examples/Closures.speech-info.json").path
    let report = try Engine.run(["stream-profile", fixture, "--chunk", "0.05", "--emotion", "happy", "--seed", "77"])
    #expect(report.contains("96 samples at 60 Hz") && report.contains("Largest difference from the offline bake: 0.0"))
    #expect(throws: StudioError.self) { try Engine.run(["stream", fixture, "--chunk", "0.05"]) }
}

@Test func blinksStayInsidePausesWhileFearRunsTheBlinkClockAhead() throws {
    // Four seconds of speech then a 400 ms pause, repeated, under full sustained fear.
    var phones = [Phoneme](), mouth = [Segment](), t = 0.0
    for _ in 0..<6 {
        for (phone, viseme, length) in [("AA","aa",2.0), ("IY","ih",2.0), ("sil","sil",0.4)] {
            phones.append(Phoneme(phoneme: phone, start: t, end: t + length, stress: "unstressed", source: phone))
            mouth.append(Segment(viseme: viseme, start: t, end: t + length, weight: 1))
            t += length
        }
    }
    let line = Speech(duration: t, visemes: mouth, phonemeTrack: phones)
    var anchored = 0, lead = 0.0
    for seed in 0..<40 {
        var project = Project()
        project["seed"] = Double(seed)
        project["blink"] = 30
        project.reactionCues = [.init(.fear, time: 0.2, intensity: 1)]
        let driver = try Performer(project, line: line)
        lead = max(lead, driver.reactions.blinkClock(line.duration) - line.duration)
        for pause in mouth where pause.viseme == "sil" {
            let blink = driver.reactions.blinkClock(pause.start) + 0.075
            guard driver.blinks.contains(blink) else { continue }
            anchored += 1
            // The lids are fully closed on a sample inside the pause, not seconds away from it.
            let closed = (0..<driver.count).map { Double($0)/60 }.filter { driver.pose(at: $0)[.eyeBlinkLeft] > 0.9 }
            #expect(closed.contains { pause.start <= $0 && $0 <= pause.start + 0.15 })
        }
        let frames = try streamed(line, project: project, chunk: { _ in 1 })
        try expectEqual(frames, project, line, "fear seed \(seed)")
    }
    print("Blinks anchored to pauses under fear: \(anchored), blink clock ahead by up to " + String(format: "%.2f s", lead))
    #expect(anchored >= 10 && lead > 10)
}

@Test func appendCostDoesNotGrowWithTheLine() throws {
    // Two minutes in single-segment chunks with gaze and reaction controllers active.
    let line = syntheticLine(seed: 2024, segments: 1000)
    var project = variants()[3].1
    project.reactionCues = (project.reactionCues ?? []) + stride(from: 20.0, to: 100, by: 9).map {
        ReactionCue(.startle, time: $0, intensity: 1)
    }
    var stream = FaceStream(project: project)
    var costs = [Double](), total = 0
    for i in line.visemes.indices {
        let part = Speech(duration: 1, visemes: [line.visemes[i]], phonemeTrack: [line.phonemeTrack[i]])
        let payload = try JSONEncoder().encode(part)
        let final = i == line.visemes.count - 1
        let start = DispatchTime.now().uptimeNanoseconds
        let batch = try stream.append(info: payload, through: final ? line.duration : line.visemes[i].end, final: final)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        // Compare the cost per released sample so long and short segments weigh the same.
        if !batch.isEmpty && !final { costs.append(elapsed / Double(batch.count)) }
        total += batch.count
    }
    func median(_ values: ArraySlice<Double>) -> Double { values.sorted()[values.count/2] }
    let quarter = costs.count/4
    let early = median(costs[..<quarter]), late = median(costs[(costs.count-quarter)...])
    print(String(format: "Append cost per sample: first quarter %.4f ms, last quarter %.4f ms over %.0f s and %d samples",
                 early, late, line.duration, total))
    // Rebuilding the line on every append made the last quarter many times slower than the first.
    #expect(late < early * 3)
}

private let streamExamples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")

@Test func typedChunkReplayRecoversAfterBadProsodyAndMatchesTheBakedTrack() throws {
    let rows = try String(contentsOf: streamExamples.appendingPathComponent("Prosody.chunks.jsonl"), encoding: .utf8)
        .split(whereSeparator: \.isNewline)
    let style = streamExamples.appendingPathComponent("Performance.facestyle")
    let line = streamExamples.appendingPathComponent("Prosody.speech-info.json")
    let settings = ["--seed","41","--emotion","sad"]
    let styleFlag = ["--style",style.path]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("A.facetrack"), b = dir.appendingPathComponent("B.facetrack")
    _ = try Engine.run(["bake",line.path] + settings + styleFlag + ["--out",a.path])
    _ = try Engine.run(["bake",line.path] + styleFlag + settings + ["--out",b.path])
    let bytes = try Data(contentsOf:a)
    #expect(try Data(contentsOf:b) == bytes)
    let track = try Track(bytes)
    #expect(track.emotion == "sad" && track.seed == 41 && track.frames.count == 96)
    let flags = ["stream", "-"] + settings + styleFlag
    var stream = FaceStream(project: try Engine.performanceDefaults(flags,end:flags.count,emotion:nil))
    let bad = Data(#"{"through":0.1,"info":{"visemes":[],"phonemeTrack":[],"prosody":[{"energy":1}]}}"#.utf8)
    #expect(throws: DecodingError.self) { try stream.append(envelope:bad) }
    #expect(stream.through == 0)
    var frames = [FaceStream.Frame]()
    for row in rows { frames += try stream.append(envelope:Data(row.utf8)) }
    #expect(stream.finished)
    #expect(frames.map(\.seconds) == track.frames.indices.map(track.time))
    for (i, sample) in frames.enumerated() {
        try #require(sample.values == track.frames[i], "Replay mismatch at sample \(i)")
    }
    let summary = try Engine.run(["stream-profile",line.path] + settings + styleFlag)
    #expect(summary.contains("Largest difference from the offline bake: 0.0"))
    #expect(throws: StudioError.self) { try Engine.run(["stream-profile",line.path] + settings + settings) }
}

@Test func typedChunkErrorsIncludeTheLineAndKeyPath() throws {
    let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: input) }
    let bad = #"{"through":0.1,"info":{"visemes":[],"phonemeTrack":[],"prosody":[{"pitchHz":170}]}}"#
    try Data(("\n \n" + bad).utf8).write(to: input)
    do {
        _ = try Engine.run(["stream",input.path])
        Issue.record("Accepted an incomplete prosody row")
    } catch let error as StudioError {
        #expect(error.message.contains("Line 3") && error.message.contains("info.prosody[0].energy"))
    }
    let invalid = Data(#"{"duration":1,"visemes":[],"phonemeTrack":[],"emotion":"missing"}"#.utf8)
    #expect(throws: StudioError.self) { try FaceStream.profile(line:invalid) }
}
