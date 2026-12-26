import Foundation
import Testing
import FaceRuntime
@testable import StudioKit

private func fixture() throws -> Project {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Closures.speech-info.json")
    var p = Project()
    p.input = try Data(contentsOf: source)
    return p
}

@Test func frameNavigationVisitsEveryExportedKeyInBothDirections() throws {
    // The demo ends at 1.94 s, six and two thirds of a millisecond after key 116.
    for duration in [0.001, 1.0 / 60, 1.0, 1.016667, 1.94] {
        var p = Project()
        p.input = try JSONEncoder().encode(Speech(duration:duration,visemes:[],phonemeTrack:[]))
        let clock = try Engine.Session(p).frameClock
        let track = try Track(Track(Performer(p)).encoded())
        var progress = 0.0
        #expect(clock.step(from:progress,forward:false) == 0)
        for i in track.frames.indices.dropFirst() {
            progress = clock.step(from:progress,forward:true)
            #expect(progress == track.time(i) / clock.duration)
            #expect(clock.nearestFrame(to:progress*clock.duration) == i)
        }
        #expect(progress == 1)
        #expect(clock.step(from:progress,forward:true) == 1)
        for i in track.frames.indices.dropLast().reversed() {
            progress = clock.step(from:progress,forward:false)
            #expect(progress == track.time(i) / clock.duration)
        }
    }
}

@Test func frameNavigationSnapsScrubsAndLongPlayheadsToAdjacentKeys() throws {
    let clock = try Engine.Session(Project()).frameClock
    let scrub = 0.506 / clock.duration
    #expect(clock.step(from:scrub,forward:false) == 0.5 / clock.duration)
    #expect(clock.step(from:scrub,forward:true) == (31.0 / 60) / clock.duration)
    #expect(clock.step(from:1,forward:false) == (116.0 / 60) / clock.duration)
    let long = FaceFrameClock(durationMicroseconds:599_983_334)
    let penultimate = (35_999.0 / 60) / long.duration
    #expect(long.step(from:1,forward:false) == penultimate)
    #expect(long.step(from:penultimate,forward:true) == 1)
    #expect(long.step(from:penultimate.nextDown,forward:true) == 1)
    #expect(long.step(from:penultimate.nextUp,forward:false) == (35_998.0 / 60) / long.duration)
}

@Test func speechPreviewFollowsExportedKeysAndInterpolatesThroughContacts() throws {
    let speech = Speech(duration:1.58,visemes:[
        Segment(viseme:"aa",start:0,end:0.25,weight:1),
        Segment(viseme:"PP",start:0.25,end:0.5,weight:1)
    ],phonemeTrack:[])
    var project = Project()
    project.input = try JSONEncoder().encode(speech)
    project.gazeTargets = GazeSnapshot.demo
    let session = try Engine.Session(project)
    let track = try Track(Track(Performer(project)).encoded())
    let clock = session.frameClock
    // The normalized position for frame 15 multiplies back to 0.25.nextDown.
    let start = clock.step(from:track.time(14)/clock.duration,forward:true)
    let end = clock.step(from:track.time(31)/clock.duration,forward:false)
    let contact = Pose(values:session.pose(at:start))
    #expect(contact[.jawOpen] == 0 && contact[.mouthClose] == 1)
    #expect(session.preview(mode:2,time:start).metrics.first { $0.0 == "Viseme" }?.1 == "PP")
    #expect(session.description(at:end).hasPrefix("Paused,"))
    let plotted: [Shape] = [.jawOpen, .mouthFunnel, .eyeBlinkLeft]
    try #require(session.curves.count == plotted.count)
    for (shape, curve) in zip(plotted, session.curves) {
        try #require(curve.count == track.frames.count)
        for (i, value) in curve.enumerated() {
            let t = Double(i) / Double(curve.count - 1) * clock.duration
            #expect(abs(value - track.sampled(at:t)[shape.rawValue]) < 1e-6)
        }
    }
    for i in track.frames.indices.reversed() {
        #expect(session.pose(at:track.time(i)/clock.duration) == track.frames[i])
        guard i > 0 else { continue }
        let t = (track.time(i-1)+track.time(i))/2
        let actual = session.pose(at:t/clock.duration)
        let expected = track.sampled(at:t)
        #expect(zip(actual,expected).allSatisfy { abs($0-$1) < 1e-6 })
    }
}

@Test func finalGazeReleaseAndReactionDoNotReplaceThePreviousKey() throws {
    // The last full tick and terminal key are only a third of a microsecond apart.
    let duration = 0.166667
    var project = Project()
    let input = try JSONEncoder().encode(Speech(duration:duration,visemes:[],phonemeTrack:[]))
    project.input = input
    project.gazeTargets = [.init(time:0,targets:[.init(id:7,position:[1,0,2])]),
                           .init(time:duration,targets:[])]
    project.reactionCues = [.init(.startle,time:0,intensity:1)]
    let session = try Engine.Session(project)
    let driver = try Performer(project)
    let track = Track(driver)
    let before = session.frameClock.step(from:1,forward:false)
    #expect(session.attendedTarget(at:before) == 7)
    #expect(session.attendedTarget(at:1) == nil)
    let gaze = try #require(driver.gazeReplay.frames[10])
    #expect(track.frames[10][55...60] == gaze[55...60])
    #expect(track.frames[11][55...60] != gaze[55...60])
    for i in [10,11] {
        let t = track.time(i)
        #expect(driver.reactions.sample(at:t)?.blinkTime == driver.reactions.frames[i].blinkTime)
        #expect(session.pose(at:t/duration) == track.frames[i])
    }
    var stream = FaceStream(project:project)
    let streamed = try stream.append(info:input,through:duration,final:true)
    #expect(streamed.map(\.values) == track.frames)
}

@Test func articulationAndConstraints() throws {
    var p = try fixture()
    p["jaw"] = 2
    p["lip"] = 0
    p["emotion"] = 5
    let driver = try Performer(p)
    for t in [0.06,0.38,1.08,1.52] {
        let s = driver.pose(at: t)
        #expect(s[.jawOpen] == 0 && s[.mouthClose] == 1)
    }
    #expect(driver.pose(at: 0.38)[.mouthRollLower] == 1)
    #expect(driver.pose(at: 1.25)[.jawOpen] > 0.5)
    #expect(Shape.allCases.count == 52 && Set(Track.names).count == 61)
}

@Test func editorSpeechLabelsKeepHalfOpenTimingAndOverlaps() throws {
    // Tiny overlaps are allowed for rounded source timestamps. At 0.25 the
    // first matching segment is silent, but another active segment speaks.
    let segments = [
        Segment(viseme: "sil", start: 0, end: 0.250005, weight: 1),
        Segment(viseme: "PP", start: 0.25, end: 0.5, weight: 1),
        Segment(viseme: "E", start: 0.499995, end: 0.499998, weight: 1),
        Segment(viseme: "FF", start: 0.5, end: 0.5, weight: 1),
        Segment(viseme: "aa", start: 0.75.nextUp, end: 0.875, weight: 1),
        Segment(viseme: "ou", start: 0.95, end: 1.00005, weight: 1)
    ]
    var project = Project()
    project.input = try JSONEncoder().encode(Speech(duration: 1, visemes: segments, phonemeTrack: []))
    let session = try Engine.Session(project)
    for time in [0, 0.25.nextDown, 0.25, 0.250005, 0.499996, 0.5, 0.72, 0.75, 0.75.nextUp, 0.875, 1] {
        let tick = floor(time * 4) / 4
        let speaking = segments.contains { $0.start <= tick && tick < $0.end && $0.viseme != "sil" }
        let active = segments.first { $0.start <= time && time < $0.end }?.viseme ?? "sil"
        #expect(session.description(at: time).hasPrefix(speaking ? "Speaking," : "Paused,"))
        let preview = session.preview(mode: 2, time: time)
        #expect(preview.metrics.first { $0.0 == "Viseme" }?.1 == active)
    }
}

@Test func editorVisemeIndexHandlesLongHoldsAndArbitrarySeeks() throws {
    let segments = [Segment(viseme: "aa", start: 0.125, end: 498.5, weight: 1),
                    Segment(viseme: "PP", start: 599.75, end: 600.0001, weight: 1)]
    let speech = Speech(duration: 600, visemes: segments, phonemeTrack: [])
    try speech.validate()
    let timeline = VisemeTimeline(speech)
    for i in (0...2400).reversed() {
        let t = Double(i) / 4
        let expected = segments.first { $0.start <= t && t < $0.end }?.viseme ?? "sil"
        #expect(timeline.speakingAtTick(t) == (expected != "sil"))
        #expect(timeline.active(at: t) == expected)
    }
    let empty = VisemeTimeline(Speech(duration: 0.001, visemes: [], phonemeTrack: []))
    #expect(!empty.speakingAtTick(0))
    #expect(empty.active(at: 0.001) == "sil")
}

@Test func seedEmotionAndGaze() throws {
    var p = Project()
    let baseline = try Track(Performer(p)).encoded()
    #expect(try Track(Performer(p)).encoded() == baseline)
    p["seed"] += 1
    #expect(try Track(Performer(p)).encoded() != baseline)
    p["blink"] = 0
    #expect(try Performer(p).blinks.isEmpty)
    var poses = Set<[Float]>()
    for i in Engine.emotions.indices {
        p["emotion"] = Double(i)
        let pose = try Performer(p).pose(at: 0.5)
        poses.insert(pose.values)
        #expect(pose.values.prefix(52).allSatisfy { (0...1).contains($0) })
        for j in [55,58] {
            let n = pose.values[j...j+2].reduce(Float(0)) { $0 + $1 * $1 }
            #expect(abs(n - 1) < 0.0001)
        }
    }
    #expect(poses.count == 12)
}

@Test func projectExportMatchesEveryEditorFormatAndProtectsOtherDocuments() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let project = try fixture()
    let original = try project.encoded()
    let source = folder.appendingPathComponent("Line.faceproject")
    try original.write(to: source)
    #expect(throws: StudioError.self) { try Engine.export(project, to: source) }
    #expect(try Data(contentsOf: source) == original)
    let expected = try Track(Performer(project))
    for ext in ["facetrack", "json", "csv", "gltf", "glb"] {
        let file = folder.appendingPathComponent("Export." + ext.uppercased())
        let editor = folder.appendingPathComponent("Editor." + ext)
        try Engine.export(project, to: file)
        try Engine.export(project, as: ext, to: editor)
        let bytes = try Data(contentsOf: file)
        #expect(try bytes == Data(contentsOf: editor))
        switch ext {
        case "facetrack": #expect(try Track(bytes).frames == expected.frames)
        case "json": #expect(try JSONDecoder().decode(Track.self, from: bytes).encoded() == expected.encoded())
        case "csv":
            let lines = String(decoding: bytes, as: UTF8.self).split(separator: "\n")
            #expect(lines.first.map(String.init) == "seconds," + Track.names.joined(separator: ","))
            #expect(lines.count == 1 + expected.frames.count)
        default: #expect(try bytes == expected.gltf(binary: ext == "glb"))
        }
    }
}

@Test func projectExportPreservesAssetsFromUndoAndRedoIncludingFolderPins() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let folder = root.appendingPathComponent("Inputs", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("Line.faceproject")
    let timing = root.appendingPathComponent("Speech.json")
    let manifest = folder.appendingPathComponent("manifest.json")
    let original = try fixture().encoded()
    try original.write(to: source)
    try Data("original".utf8).write(to: timing)
    try Data("{}".utf8).write(to: manifest)
    var history = try HistoryTimeline(data: original, tool: Studio.cli)
    history.enable()
    try history.link(HistoryReference.make(file: timing, relativeTo: source, kind: "speech", role: "line"))
    try history.unlink(role: "line")
    try history.link(HistoryReference.make(file: folder, relativeTo: source, kind: "folder", role: "takes"))
    try history.undo()
    #expect(history.references.isEmpty)
    try history.encoded().write(to: source)
    let changed = Data("new timing".utf8)
    try changed.write(to: timing, options: .atomic)
    let alias = root.appendingPathComponent("Alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
    for output in [timing, manifest, alias.appendingPathComponent("manifest.json")] {
        #expect(throws: StudioError.self) { try Engine.exportProject(at: source, to: output) }
    }
    #expect(try Data(contentsOf: timing) == changed)
    #expect(try Data(contentsOf: manifest) == Data("{}".utf8))
    let nested = folder.appendingPathComponent("Nested", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: false)
    try fm.removeItem(at: timing)
    try fm.removeItem(at: manifest)
    for output in [timing, manifest, folder.appendingPathComponent("New.csv"),
                   alias.appendingPathComponent("Nested/Animation.glb")] {
        #expect(throws: StudioError.self) { try Engine.exportProject(at: source, to: output) }
        #expect(!fm.fileExists(atPath: output.path))
    }
    let independent = root.appendingPathComponent("Performance.facetrack")
    try Engine.exportProject(at: source, to: independent)
    try Engine.exportProject(at: source, to: independent)
    #expect(try Data(contentsOf: independent) == Track(Performer(fixture())).encoded())
}

@MainActor @Test func projectExportReservesMissingNamesAfterSaveAsAndAllowsNewDocuments() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let copy = root.appendingPathComponent("Copy", isDirectory: true)
    try fm.createDirectory(at: copy, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let project = try fixture()
    let source = root.appendingPathComponent("Line.faceproject")
    let savedAs = copy.appendingPathComponent("Line.faceproject")
    let input = root.appendingPathComponent("Speech.json")
    try project.encoded().write(to: source)
    try Data("speech".utf8).write(to: input)
    var draft = try HistoryTimeline(data: project.encoded(), tool: Studio.cli)
    draft.enable()
    try draft.link(HistoryReference.make(file: input, relativeTo: source, kind: "speech", role: "line"))
    let linked = draft
    let alias = root.appendingPathComponent("Alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: copy)
    let unavailable = alias.appendingPathComponent("speech.json")
    let independent = copy.appendingPathComponent("Performance.json")
    // Before the first save, the editor knows the intended URL and the links.
    await #expect(throws: StudioError.self) {
        try await Engine.exportEditor(project, as: "json", to: unavailable) { (savedAs, linked) }
    }
    try await Engine.exportEditor(project, as: "json", to: independent) { (savedAs, linked) }
    #expect(fm.fileExists(atPath: independent.path))
    try linked.encoded().write(to: savedAs)
    await #expect(throws: StudioError.self) {
        try await Engine.exportEditor(project, as: "json", to: unavailable) { (savedAs, linked) }
    }
    #expect(!fm.fileExists(atPath: unavailable.path))
    let free = root.appendingPathComponent("Untitled.json")
    try await Engine.exportEditor(project, as: "json", to: free) { (nil, nil) }
    #expect(try Data(contentsOf: free) == Data(contentsOf: independent))
}

@MainActor @Test func projectExportRechecksUnsavedEditorLinksAndOutputChanges() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let project = try fixture()
    let source = root.appendingPathComponent("Line.faceproject")
    let output = root.appendingPathComponent("Speech.json")
    try project.encoded().write(to: source)
    let prior = Data("timing".utf8), changed = Data("incoming edit".utf8)
    try prior.write(to: output)
    var draft = try HistoryTimeline(data: project.encoded(), tool: Studio.cli)
    draft.enable()
    try draft.link(HistoryReference.make(file: output, relativeTo: source, kind: "speech", role: "dialogue"))
    let linked = draft
    var checks = 0
    await #expect(throws: StudioError.self) {
        try await Engine.exportEditor(project, as: "json", to: output) {
            checks += 1
            return (source, checks > 1 ? linked : nil)
        }
    }
    #expect(checks == 2)
    #expect(try Data(contentsOf: output) == prior)
    checks = 0
    await #expect(throws: StudioError.self) {
        try await Engine.exportEditor(project, as: "json", to: output) {
            checks += 1
            if checks == 2 { try? changed.write(to: output, options: .atomic) }
            return (source, nil)
        }
    }
    #expect(try Data(contentsOf: output) == changed)
}

@Test func trackRuntimeAndCorruption() throws {
    let track = try Track(Performer(fixture()))
    let data = try track.encoded()
    let decoded = try Track(data)
    #expect(decoded.frames == track.frames)
    #expect(try decoded.encoded() == data)
    data.withUnsafeBytes { bytes in
        var handle = face_track()
        #expect(face_open(&handle, bytes.baseAddress, bytes.count) == 1)
        var out = [Float](repeating: 0, count: 61)
        #expect(face_eval(&handle, -1, &out) == 1)
        #expect(abs(out[Shape.mouthClose.rawValue] - track.frames[0][Shape.mouthClose.rawValue]) < 0.0001)
        #expect(face_eval(&handle, .nan, &out) == 0)
        #expect(face_eval(&handle, 3, &out) == 1)
        for i in 0..<61 { #expect(abs(out[i] - track.frames.last![i]) < 0.0001) }
        #expect(face_eval(&handle, 0.125, &out) == 1)
        let j = Shape.jawOpen.rawValue
        #expect(abs(out[j] - (track.frames[7][j] + track.frames[8][j])/2) < 0.00001)
    }
    #expect(throws: StudioError.self) { try Track(Data(data.dropLast())) }
    for i in [0,4,6,8,12,20,28,35,32+4*57+3] {
        var broken = data
        broken[i] = 255
        #expect(throws: StudioError.self) { try Track(broken) }
    }
}

@Test func rejectsImpossibleTiming() throws {
    var p = Project()
    let invalid = Speech(duration: 0.6, visemes: [Segment(viseme: "aa", start: 0, end: 1, weight: 1)], phonemeTrack: [])
    p.input = try JSONEncoder().encode(invalid)
    #expect(throws: StudioError.self) { try Performer(p) }
    #expect(throws: StudioError.self) { try Prosody.read(Data(repeating: 0, count: 44), duration: 1) }
}

@Test func neutralSilenceAndShortLines() throws {
    var p = Project()
    let short = Speech(duration: 0.001, visemes: [], phonemeTrack: [])
    p.input = try JSONEncoder().encode(short)
    let t = try Track(Performer(p))
    #expect(t.frames.count == 2)
    #expect(try Track(t.encoded()).frames.count == 2)
    for i in Engine.modes.indices {
        let view = try Engine.preview(p, mode: i, time: 1)
        #expect(!view.mesh.vertices.isEmpty)
        #expect(view.curves.count == 3)
    }
}

@Test func morphTargetTopologyAndChannels() throws {
    let track = try Track(Performer(Project()))
    let gltf = try track.gltf()
    let root = try #require(try JSONSerialization.jsonObject(with: gltf) as? [String: Any])
    let meshes = try #require(root["meshes"] as? [[String: Any]])
    let primitives = try #require(meshes.first?["primitives"] as? [[String: Any]])
    let targets = try #require(primitives.first?["targets"] as? [[String: Int]])
    #expect(targets.count == 52)
    let names = try #require(meshes.first?["extras"] as? [String: [String]])
    #expect(names["targetNames"] == Array(Track.names.prefix(52)))
}

@Test func speechAttachmentAndDuration() throws {
    let project = try fixture()
    let frames = 37_920 // 1.58 seconds of digital silence
    var bytes = Data()
    func u16(_ n: Int) {
        bytes.append(UInt8(truncatingIfNeeded: n))
        bytes.append(UInt8(truncatingIfNeeded: n >> 8))
    }
    func u32(_ n: Int) { u16(n); u16(n >> 16) }
    bytes.append(contentsOf: "RIFF".utf8)
    u32(36 + frames * 2)
    bytes.append(contentsOf: "WAVEfmt ".utf8)
    u32(16); u16(1); u16(1); u32(24000); u32(48000); u16(2); u16(16)
    bytes.append(contentsOf: "data".utf8)
    u32(frames * 2)
    bytes.append(Data(repeating: 0, count: frames * 2))
    let linked = try Engine.attachingSpeech(bytes, named: "silence.wav", to: project)
    #expect(linked.speechData == bytes)
    #expect(linked.features?.count == 79)
    #expect(linked.features?.allSatisfy { $0.energy == 0 && $0.pitchHz == 0 } == true)
    let restored = try Project.read(linked.encoded())
    #expect(restored == linked)
    let session = try Engine.Session(restored)
    #expect(session.preview(mode: 0, time: 0.3).duration == 1.58)
    #expect(try Engine.attachingSpeech(nil, named: nil, to: restored) == project)
    #expect(throws: StudioError.self) { try Engine.attachingSpeech(bytes, named: "long.wav", to: Project()) }
    bytes[22] = 2
    #expect(throws: StudioError.self) { try Engine.attachingSpeech(bytes, named: "stereo.wav", to: project) }
}

@Test func streamingIsEquivalentToOfflineAndRejectsLateData() throws {
    let p = try fixture()
    let line = try Performer(p)
    let expected = Track(line)
    var stream = FaceStream(project: p)
    var samples: [FaceStream.Frame] = []
    for i in line.speech.visemes.indices {
        let v = line.speech.visemes[i]
        let chunk = Speech(duration: line.speech.duration, visemes: [v], phonemeTrack: [line.speech.phonemeTrack[i]])
        let payload = try JSONEncoder().encode(chunk)
        let final = i == line.speech.visemes.count - 1
        let batch = try stream.append(info: payload, through: v.end, final: final)
        if !final {
            #expect(batch.allSatisfy { $0.seconds + FaceStream.lookAhead < v.end })
            #expect(throws: StudioError.self) { try stream.append(info: payload, through: v.end + 0.01) }
        }
        samples += batch
    }
    #expect(stream.finished)
    #expect(samples.map(\.values) == expected.frames)
    #expect(samples.map(\.seconds) == expected.frames.indices.map { expected.time($0) })
    #expect(throws: StudioError.self) { try stream.append(info: Data(), through: 2, final: true) }
}

@Test func editablePoseAndStyleRoundTrip() throws {
    var p = try fixture()
    let base = try Performer(p).pose(at: 1.25)[.jawOpen]
    p.language = "ja"
    p.poseEdits = ["aa": ["jawOpen": 0.05, "mouthPucker": 0.85]]
    let bytes = try FaceStyle(project: p).encoded()
    let restored = try FaceStyle.applying(bytes, to: fixture())
    #expect(restored.input == p.input)
    #expect(restored.poseEdits == p.poseEdits)
    #expect(restored.language == "ja")
    #expect(try FaceStyle(project: restored).encoded() == bytes)
    let edited = try Performer(restored).pose(at: 1.25)
    #expect(edited[.jawOpen] < base)
    #expect(edited[.mouthPucker] > 0.4)
    p.poseEdits = ["PP": ["mouthClose": 0]]
    #expect(try Performer(p).pose(at: 0.05)[.mouthClose] == 1)
    p.poseEdits = ["aa": ["unknown": 2]]
    #expect(throws: StudioError.self) { try FaceStyle(project: p).encoded() }
}

@Test func thirtySecondAudioClockDoesNotAccumulateFrameDrift() throws {
    let duration = 30.0
    var p = Project()
    p.input = try JSONEncoder().encode(Speech(duration:duration, visemes: [], phonemeTrack: []))
    let session = try Engine.Session(p)
    let driver = try Performer(p)
    #expect(driver.count == 1801)
    var maxError = 0.0
    for frame in 0..<driver.count {
        let seconds = Double(frame)/60
        let progress = PlaybackClock.progress(wallTime: seconds*1.02 + 0.003, audioTime: seconds, duration: duration)
        maxError = max(maxError,abs(progress*duration-seconds))
        if frame.isMultiple(of: 60) {
            #expect(session.pose(at:progress) == driver.pose(at:seconds).values)
        }
    }
    #expect(maxError < 1.0/60)
    #expect(PlaybackClock.progress(wallTime: 31, audioTime: nil, duration: duration) == 1)
    #expect(PlaybackClock.progress(wallTime: 12, audioTime: 0, duration: duration) == 0)
    #expect(PlaybackClock.progress(wallTime: 15, audioTime: .nan, duration: duration) == 0.5)
}
