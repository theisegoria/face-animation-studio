import CompanionFixtures
import CompanionFormat
import Foundation
import Testing
@testable import StudioKit

private let examples = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
private let held = examples.appendingPathComponent("Held.facecapture")

private func shifted(_ track: Track, _ count: Int) -> Track {
    let data = track.frames.indices.map { track.frames[max(0,min(track.frames.count-1,$0-count))] }
    return Track(captured:data,durationMicroseconds:track.durationMicroseconds,emotion:track.emotion)
}

private func synthetic(periodic: Bool) throws -> ImportedCapture {
    let fixture = try SyntheticFaceCapture.make(seconds:3,audio:false)
    let mouth = try #require(FaceFrame.blendShapeNames.firstIndex(of:"jawOpen"))
    var frames = fixture.frames
    for index in frames.indices {
        frames[index].values[mouth] = periodic ? Float(index%10)/10 : Float((index*17+index*index*3)%239)/239
    }
    let bundle = try FaceCapture(captureId:SyntheticFaceCapture.captureId,createdAt:Date(timeIntervalSince1970:1_700_000_000),
                                 app:fixture.manifest.app,
                                 device:fixture.manifest.device,clock:fixture.manifest.clock,notes:"Synthetic",
                                 studio:fixture.studio,frames:frames,audio:nil,speech:nil,words:nil)
    return try ImportedCapture(bundle)
}

@Test func alignmentUsesTheSameReliableFramesForEveryOffset() throws {
    let take = try CaptureImport.read(held)
    let delayed = shifted(take.track,5)
    let report = try CaptureAlignment.review(take,bake:delayed,frames:take.fullRange)
    let shipped = examples.appendingPathComponent("Delayed.facetrack")
    #expect(try delayed.encoded() == Data(contentsOf:shipped))
    let fromFile = try CaptureAlignment.ReferenceTrack(contentsOf:shipped).review(take,frames:take.fullRange)
    #expect(try fromFile.json() == report.json())
    #expect(report.selection.frameCount == 301 && report.selection.heldSamples == 35)
    #expect(report.usableFrames == 248 && report.interpolatedFrames == 3 && report.excludedEdges == 18)
    #expect(report.scores.count == 97 && report.outcome == .resolved)
    #expect(report.channels.count == 27 && report.alignedRMS == 0)
    #expect(report.words.map(\.used) == [45,25,30,10])
    #expect(report.words.allSatisfy { $0.alignedRMS == 0 })
    let offset = try #require(report.offsetMS)
    #expect(abs(offset-5000.0/60) < 1e-8)
    // Independent reference for all 97 shifts. The known fixture has one
    // varying mouth channel and a 29-frame tracking loss in its interior.
    let jaw = try #require(Track.names.firstIndex(of:"jawOpen"))
    let eligible = (12...288).filter { !(91...119).contains($0) }
    var worst = 0.0
    for score in report.scores {
        var sum = 0.0
        for i in eligible {
            let x = Double(i)+Double(score.quarterFrames)/4
            let left = Int(x), fraction = x-Double(left)
            let a = Double(delayed.frames[left][jaw])
            let b = Double(delayed.frames[min(left+1,300)][jaw])
            let error = Double(take.track.frames[i][jaw])-(a+(b-a)*fraction)
            sum += error*error
        }
        let rms = sqrt(sum/Double(eligible.count*27))
        worst = max(worst,abs(score.rms-rms))
    }
    #expect(worst < 1e-10)
    print("Held · 248 reliable samples · offset \(offset) ms · original \(report.originalRMS ?? -1) · fitted \(report.alignedRMS ?? -1) · maximum score error \(worst)")
}

@Test func alignmentOmitsUntrackedAndEdgeOnlyErrors() throws {
    let take = try CaptureImport.read(held)
    var rows = take.track.frames
    let jaw = try #require(Track.names.firstIndex(of:"jawOpen"))
    for i in rows.indices where i < 12 || i > 288 || (91...119).contains(i) { rows[i][jaw] = 1 }
    let altered = Track(captured:rows,durationMicroseconds:take.track.durationMicroseconds,emotion:"neutral")
    let legacy = try CaptureCompare.compare(capture:take.track,bake:altered)
    let report = try CaptureAlignment.review(take,bake:altered,frames:take.fullRange)
    #expect(legacy.jawMouth > 0.01 && report.originalRMS == 0 && report.offsetMS == 0)
    let missing = try CaptureAlignment.review(take,bake:altered,frames:91...119)
    #expect(missing.outcome == .insufficientSupport && missing.usableFrames == 0)
    #expect(missing.words.count == 1 && missing.words.first?.used == 0 && missing.words.first?.originalRMS == nil)
    #expect(missing.channels.isEmpty && missing.originalRMS == nil && missing.offsetMS == nil)
    print("Edge and hold perturbation · standard RMS \(legacy.jawMouth) · fixed sample RMS \(report.originalRMS ?? -1)")
}

@Test func alignmentSuppressesLowMotionPeriodicAndBoundaryGuesses() throws {
    let periodic = try synthetic(periodic:true)
    let tied = try CaptureAlignment.review(periodic,bake:periodic.track,frames:periodic.fullRange)
    #expect(tied.outcome == .ambiguous && tied.offsetMS == nil && tied.alignedRMS == nil)
    #expect(tied.channels.allSatisfy { $0.alignedRMS == nil } && tied.scores.count == 97)
    let take = try synthetic(periodic:false)
    for shift in [-12,-5,0,5,12] {
        let report = try CaptureAlignment.review(take,bake:shifted(take.track,shift),frames:take.fullRange)
        if abs(shift) == 12 {
            #expect(report.outcome == .atLimit && report.offsetMS == nil)
        } else {
            let offset = try #require(report.offsetMS)
            #expect(abs(offset-Double(shift)*1000/60) < 1e-8)
            #expect(report.alignedRMS == 0 && report.outcome == .resolved)
        }
    }
    let still = try CaptureImport.read(held)
    let quiet = try CaptureAlignment.review(still,bake:still.track,frames:15...60)
    #expect(quiet.outcome == .limitedMotion && quiet.offsetMS == nil && quiet.scores.isEmpty)
}

@Test func alignmentRequiresHalfASecondOfEligibleFrames() throws {
    let take = try synthetic(periodic:false)
    let short = try CaptureAlignment.review(take,bake:take.track,frames:12...41)
    #expect(short.outcome == .insufficientSupport && short.usableFrames == 30 && short.offsetMS == nil)
    let justEnough = try CaptureAlignment.review(take,bake:take.track,frames:12...42)
    #expect(justEnough.offsetMS == 0 && justEnough.usableFrames == 31)
    let tiny = Track(captured:Array(take.track.frames.prefix(7)),durationMicroseconds:100000,emotion:"neutral")
    let clipped = try CaptureAlignment.review(take,bake:tiny,frames:take.fullRange)
    #expect(clipped.outcome == .insufficientSupport && clipped.usableFrames == 0)
    #expect(clipped.excludedEdges == take.frameCount && clipped.scores.isEmpty)
    #expect(throws:StudioError.self) { try CaptureAlignment.review(take,bake:tiny,frames:7...7) }
    #expect(throws:StudioError.self) { try CaptureAlignment.review(take,bake:tiny,frames:0...Int.max) }
}

@Test func alignmentCommandKeepsWordTextPrivateAndParsesBothInputs() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:dir) }
    let take = try CaptureImport.read(held)
    let binary = dir.appendingPathComponent("line.facetrack"), json = dir.appendingPathComponent("line.json")
    try take.write(to:binary)
    try take.write(to:json)
    let args = ["align-capture",held.path]
    let query = ["--range","words:2:3","--json","--require-offset"]
    let report = try CaptureCommand.run(args+["--track",binary.path]+query)
    #expect(try CaptureCommand.run(args+["--track",json.path]+query) == report)
    let expected = try CaptureAlignment.review(take,bake:take.track,frames:139...248)
    #expect(try report == expected.json())
    #expect(expected.words.map(\.index) == [2,3] && expected.usableFrames == 110)
    for privateText in ["\"Look\"","\"left\"",take.report.prompt,take.report.device,take.report.captureId] {
        #expect(!report.contains(privateText))
    }
    let project = examples.appendingPathComponent("Sample.faceproject")
    let appResult = try CaptureAlignment.review(take,with:Project.read(Data(contentsOf:project)),frames:take.fullRange)
    #expect(try CaptureCommand.run(args+["--project",project.path,"--json"]) == appResult.json())
    #expect(try CaptureCommand.run(args+["--track",binary.path,"--range","longest"]).contains("120–297"))
    for bad in [[],["--track",binary.path,"--range","1:2","--require-offset"],["--track",binary.path,"--json","--json"],
                ["--track",binary.path,"--range","-1:2"],["--track",binary.path,"--range","words:0:99"],
                ["--project",project.path,"--track",binary.path],["--track",binary.path,"--out",dir.path]] {
        #expect(throws:StudioError.self) { try CaptureCommand.run(args+bad) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath:dir.path).sorted() == ["line.facetrack","line.json"])
}

@Test func alignmentUsesSavedHistoryCursorAndKeepsAnImmutableTrack() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:directory) }
    let source = directory.appendingPathComponent("line.faceproject")
    let take = try CaptureImport.read(held)
    let initial = Project()
    var changed = initial
    changed["jaw"] = 0
    var history = try HistoryTimeline(data:initial.encoded(),tool:Studio.cli)
    history.enable()
    try history.record(changed.encoded(),op:"Reduce jaw activity")
    let arguments = ["align-capture",held.path,"--project",source.path,"--json"]
    var states = [String]()
    for current in [changed,initial] {
        let bytes = try history.encoded()
        try bytes.write(to:source)
        let actual = try CaptureCommand.run(arguments)
        let expected = try CaptureAlignment.review(take,with:current,frames:take.fullRange)
        #expect(try actual == expected.json())
        #expect(try Data(contentsOf:source) == bytes)
        states.append(actual)
        if current == changed { try history.undo() }
    }
    #expect(states[0] != states[1])
    for ext in ["facetrack","json"] {
        let url = directory.appendingPathComponent("line."+ext)
        try take.write(to:url)
        let track = try CaptureAlignment.ReferenceTrack(contentsOf:url)
        let payload = try Data(contentsOf:url)
        try payload.dropLast(payload.count/2).write(to:url)
        #expect(throws:(any Error).self) { try CaptureAlignment.ReferenceTrack(contentsOf:url) }
        let snapshot = try track.review(take,frames:take.fullRange)
        #expect(snapshot.offsetMS == 0 && snapshot.originalRMS == 0)
    }
}
