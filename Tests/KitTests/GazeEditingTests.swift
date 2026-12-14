import Foundation
import FaceRuntime
import Testing
@testable import StudioKit

private let samples = URL(fileURLWithPath:#filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")

private func attention() throws -> [GazeSnapshot] {
    try GazeSnapshot.read(Data(contentsOf:samples.appendingPathComponent("Attention.targets.json")))
}

@Test func gazeEditBetweenSnapshotsProjectsMotionAndPreservesLaterKeys() throws {
    let original = try attention()
    let cursor = try GazeCursor(original, at:0.6)
    #expect(!cursor.isKey && cursor.previousTime == 0.45 && cursor.nextTime == 0.7)
    var draft = cursor.snapshot
    #expect(draft.targets.map(\.id) == [1,2])
    #expect(abs(draft.targets[0].position.x + 0.35) < 1e-12)
    #expect(abs(draft.targets[1].position.x - 0.755) < 1e-12)
    #expect(abs(draft.targets[1].position.y - 0.285) < 1e-12)
    draft.targets.removeLast()
    let inserted = try cursor.saving(draft)
    #expect(inserted.count == original.count + 1)
    #expect(inserted[3...] == original[2...])
    let same = try GazeCursor(inserted, at:0.6.nextUp)
    #expect(same.isKey && same.snapshot.time == 0.6 && same.nextTime == 0.7)
    #expect(try same.deleting() == original)
    #expect(throws: StudioError.self) { try cursor.deleting() }
    let prior = try GazeCursor(Array(original.dropFirst()), at:0.2)
    #expect(prior.snapshot.targets.isEmpty && prior.snapshot.head == nil && prior.previousTime == nil)
    let head = try GazeCursor(original, at:0.8)
    #expect(abs((head.snapshot.head?.rotation.y ?? 0) - .pi/18) < 1e-12)
    let tail = try GazeCursor(original,at:1.5)
    #expect(tail.snapshot.targets.isEmpty && tail.nextTime == nil)
}

@Test func gazeEditEnforcesRuntimeLimitsAndKeepsIDsStable() throws {
    let cursor = try GazeCursor([],at:0)
    var draft = cursor.snapshot
    for _ in 0..<8 { try draft.addTarget() }
    #expect(throws:StudioError.self) { try draft.addTarget() }
    draft.targets.remove(at:2)
    try draft.addTarget()
    #expect(draft.targets.map(\.id) == [1,2,4,5,6,7,8,3])
    #expect(try cursor.saving(draft) == [draft])
    draft.targets[0].id = 2
    #expect(throws:StudioError.self) { try cursor.saving(draft) }
    draft.targets[0].id = 1
    draft.head = HeadTransform(rotation:[4,0,0])
    #expect(throws:StudioError.self) { try cursor.saving(draft) }
    for t in [-1,601,Double.nan,Double.infinity] {
        #expect(throws:StudioError.self) { try GazeCursor([],at:t) }
    }
}

@Test func gazeEditCLIReproducesTheAuthoredSceneAndRejectsInvalidInput() throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:work) }
    var file = "new"
    let edits = [
        ["0","set","1","-0.65,0.05,2","0.5,0,0","0.35"],
        ["0.45","set","2","0.8,0.3,2","-0.3,-0.1,0","1"],
        ["0.7","head","0,0,0","0,10,0"],
        ["1","remove","1"],
        ["1.4","release"]
    ]
    for (n,edit) in edits.enumerated() {
        let path = work.appendingPathComponent("\(n).json").path
        _ = try Engine.run(["gaze-edit",file] + edit + ["--out",path])
        file = path
    }
    let data = try Data(contentsOf:URL(fileURLWithPath:file))
    #expect(try data == GazeSnapshot.encoded(attention()))
    #expect(throws:(any Error).self) { try Engine.run(["gaze-edit",file,"0","release","--out",file]) }
    #expect(try Data(contentsOf:URL(fileURLWithPath:file)) == data)
    let invalid = work.appendingPathComponent("Rejected.json")
    for edit in [["set","0","1,2,3","0,0,0","0.2"],["set","1","0,1","0,0,0","1"],
                 ["set","1","0,0,1","nan,0,0","1"],["head","0,0,0","0,181,0"],
                 ["head","0,0,0","0,1,2,3"],["remove","77"],["delete"],["release","extra"]] {
        let args = ["gaze-edit",file,"0.3"] + edit + ["--out",invalid.path]
        #expect(throws:StudioError.self) { try Engine.run(args) }
        #expect(!FileManager.default.fileExists(atPath:invalid.path))
    }
}

@Test func gazeEditProjectHistoryPreservesStyleAndExportsOnlyCoordinates() throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:work,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:work) }
    var project = Project()
    project.gazeSettings = GazeSettings()
    project.gazeSettings?.pursuit = 22
    project.gazeTargets = try attention()
    project.reactionCues = ReactionCue.demo
    project.name = "Private line name"
    var history = try HistoryTimeline(data:project.encoded(),tool:Studio.cli)
    history.enable()
    let source = work.appendingPathComponent("Before.faceproject")
    let updated = work.appendingPathComponent("After.faceproject")
    let output = work.appendingPathComponent("World.targets.json")
    try history.encoded().write(to:source)
    _ = try Engine.run(["gaze-edit",source.path,"0.52","release","--out",updated.path])
    var next = try HistoryTimeline(data:Data(contentsOf:updated),tool:Studio.cli)
    #expect(next.cursor == 1 && next.steps.count == 1)
    let changed = try Project.read(next.current)
    #expect(changed.gazeSettings == project.gazeSettings && changed.reactionCues == project.reactionCues)
    let report = try Engine.run(["gaze-review",updated.path,"0.55"])
    #expect(!report.contains("attendedID") && !report.contains(project.name))
    _ = try Engine.run(["gaze-export",updated.path,"--out",output.path])
    let exported = try Data(contentsOf:output)
    #expect(try GazeSnapshot.read(exported) == changed.gazeTargets)
    #expect(!String(decoding:exported,as:UTF8.self).contains(project.name))
    try next.undo()
    #expect(try Project.read(next.current) == project)
    try next.redo()
    #expect(try Project.read(next.current) == changed)
}

@Test func gazeEditReadoutMatchesC99AttentionAndStreamingAcrossSeeks() throws {
    let keys = try attention()
    var project = Project()
    project.gazeTargets = keys
    project.input = try Data(contentsOf:samples.appendingPathComponent("Silent.json"))
    let session = try Engine.Session(project)
    var controller = try GazeController(seed:42)
    var ids = [UInt32?]()
    let track = try Track(Performer(project))
    for frame in 0...120 {
        let t = Double(frame)/60
        let current = try #require(keys.last { $0.time <= t })
        try controller.set(current,age:t-current.time)
        var pose = Pose().values
        try controller.step(seconds:frame == 0 ? 0 : t-Double(frame-1)/60,pose:&pose)
        ids.append(controller.attendedID)
        if controller.attendedID != nil {
            #expect(track.frames[frame][55...60] == pose[55...60])
        }
    }
    #expect(ids[30] == 1 && ids[67] == 2 && ids[90] == nil)
    for frame in (0...120).reversed() {
        #expect(session.attendedTarget(at:Double(frame)/120) == ids[frame])
    }
    let line = samples.appendingPathComponent("Closures.speech-info.json")
    let result = try Engine.run(["stream-profile",line.path,"--targets",samples.appendingPathComponent("Attention.targets.json").path,
                                 "--reactions",samples.appendingPathComponent("Reactions.json").path])
    #expect(result.contains("96 samples") && result.contains("Largest difference from the offline bake: 0.0"))
}
