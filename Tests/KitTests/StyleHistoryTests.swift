import Foundation
import Testing
@testable import StudioKit

@Test func styleHistoryKeepsLineDataSeparate() throws {
    var line = Project()
    line.input = Data(#"{"duration":2,"visemes":[],"phonemeTrack":[]}"#.utf8)
    line.inputName = "Test line"
    line.emotionText = EmotionText("Line data stays here.")
    line.gazeTargets = GazeSnapshot.demo
    line.reactionCues = ReactionCue.demo
    var legacy = try FaceStyle(project:line).encoded()
    legacy.append(10)
    var editor = try FaceStyleHistory(data:legacy)
    #expect(editor.style.version == 1)
    #expect(try editor.encoded() == legacy)
    #expect(try !editor.apply(.language("en")))
    #expect(!editor.history.enrolled)
    try editor.apply(.language("ja"))
    try editor.apply(.pose(viseme:"aa",channel:"jawOpen",weight:0.32))
    try editor.apply(.gaze(GazeSettings()))
    #expect(editor.style.version == 2)
    try editor.apply(.reaction(.startle,ReactionStyle(.startle)))
    try editor.apply(.lexicon(emotion:"happy",words:EmotionLexicon(intensifiers:["とても"])))
    #expect(editor.style.version == 3)
    let bytes = try editor.encoded()
    #expect(try FaceStyle.read(bytes) == editor.style)
    // A reader that knows the active style version can ignore the suite key.
    #expect(try JSONDecoder().decode(FaceStyle.self,from:bytes) == editor.style)
    let applied = try FaceStyle.applying(bytes,to:line)
    #expect(applied.input == line.input && applied.inputName == line.inputName)
    #expect(applied.emotionText == line.emotionText)
    #expect(applied.gazeTargets == line.gazeTargets && applied.reactionCues == line.reactionCues)
    #expect(applied.language == "ja" && applied.poseEdits?["aa"]?["jawOpen"] == 0.32)
    try editor.apply(.lexicon(emotion:"happy",words:nil))
    #expect(editor.style.version == 2)
    try editor.apply(.reaction(.startle,nil))
    try editor.apply(.gaze(nil))
    #expect(editor.style.version == 1)
    while editor.history.cursor > 0 { try editor.undo() }
    #expect(editor.history.current == legacy)
    try editor.apply(.expression("surprise"))
    #expect(editor.history.steps.count == 1)
    #expect(throws:HistoryError.self) { try editor.redo() }
}

@Test func styleHistoryRejectsInvalidEditsAndMalformedStyles() throws {
    let style = FaceStyle(project:Project())
    var editor = try FaceStyleHistory(style:style)
    try editor.apply(.control("blink",22))
    let before = editor
    var invalidGaze = GazeSettings()
    invalidGaze.eyeLimit = 91
    var invalidReaction = ReactionStyle(.startle)
    invalidReaction.onset = -1
    let invalid: [FaceStyleEdit] = [
        .language("unknown"),.expression("unknown"),.control("seed",1.5),.control("blink",61),
        .control("gaze",.nan),.control("unknown",0),.pose(viseme:"aa",channel:"bad",weight:0.2),
        .pose(viseme:"aa",channel:"jawOpen",weight:1.1),.gaze(invalidGaze),.reaction(.startle,invalidReaction),
        .lexicon(emotion:"happy",words:EmotionLexicon(intensifiers:[""]))
    ]
    for edit in invalid {
        #expect(throws:StudioError.self) { try editor.apply(edit) }
        #expect(editor == before)
    }
    var object = try #require(JSONSerialization.jsonObject(with:style.encoded()) as? [String:Any])
    object["version"] = 2
    #expect(throws:StudioError.self) { try FaceStyle.read(JSONSerialization.data(withJSONObject:object)) }
    object["version"] = 1
    object["emotionText"] = ["text":"Project only"]
    #expect(throws:StudioError.self) { try FaceStyleHistory(data:JSONSerialization.data(withJSONObject:object)) }
    var wrapped = try #require(JSONSerialization.jsonObject(with:editor.encoded()) as? [String:Any])
    wrapped["language"] = "ja"
    #expect(throws:HistoryError.self) { try FaceStyle.read(JSONSerialization.data(withJSONObject:wrapped)) }
}

@Test func editorStyleSaveKeepsHistoryAndLinkedAssets() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let output = folder.appendingPathComponent("Style.facestyle")
    let plain = FaceStyle(project: Project())
    try plain.save(to: output)
    #expect(try Data(contentsOf: output) == plain.encoded())
    var editor = try FaceStyleHistory(data: Data(contentsOf: output))
    try editor.apply(.language("ja"))
    let rig = folder.appendingPathComponent("Rig.glb")
    try Data("mesh".utf8).write(to: rig)
    let ref = try HistoryReference.make(file: rig, relativeTo: output, kind: "mesh", role: "rig")
    var history = editor.history
    try history.link(ref)
    try history.encoded().write(to: output)
    try plain.save(to: output)
    let bytes = try Data(contentsOf: output)
    var saved = try FaceStyleHistory(data: bytes)
    #expect(saved.style == plain && saved.history.references == [ref])
    #expect(saved.history.cursor == history.cursor + 1)
    try plain.save(to: output)
    #expect(try Data(contentsOf: output) == bytes)
    try saved.undo()
    #expect(saved.style == editor.style && saved.history.references == [ref])
    let project = folder.appendingPathComponent("Other.faceproject")
    let original = try Project().encoded()
    try original.write(to: project)
    #expect(throws: StudioError.self) { try plain.save(to: project) }
    #expect(try Data(contentsOf: project) == original)
}

@Test func styleHistoryCLIAndPlainExport() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("style-edits-"+UUID().uuidString)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:dir) }
    let base = dir.appendingPathComponent("base.facestyle")
    _ = try Engine.run(["style-edit","new","--out",base.path])
    let original = try Data(contentsOf:base)
    let commands = [
        ["language","ja"], ["expression","surprise"], ["control","blink","26"],
        ["pose","aa","jawOpen","0.5"], ["gaze","dwell","1.3"],
        ["reaction","startle","decay","0.4"], ["reaction-pose","startle","browInnerUp","0.55"],
        ["lexicon","happy","intensifiers","とても","本当に"]
    ]
    var current = base
    for (index,fields) in commands.enumerated() {
        let next = dir.appendingPathComponent("step-\(index).facestyle")
        _ = try Engine.run(["style-edit",current.path] + fields + ["--out",next.path])
        current = next
    }
    let editor = try FaceStyleHistory(data:Data(contentsOf:current))
    #expect(editor.history.cursor == commands.count)
    #expect(editor.style.language == "ja" && editor.style.values["blink"] == 26)
    #expect(editor.style.values["emotion"] == 5)
    #expect(editor.style.gaze?.dwell == 1.3)
    #expect(editor.style.reactions?["startle"]?.decay == 0.4)
    #expect(editor.style.reactions?["startle"]?.pose["browInnerUp"] == 0.55)
    #expect(editor.style.emotionLexicons?["happy"]?.intensifiers == ["とても","本当に"])
    let plain = dir.appendingPathComponent("plain.facestyle")
    _ = try Engine.run(["style-edit",current.path,"plain","--out",plain.path])
    #expect(try Data(contentsOf:plain) == editor.style.encoded())
    #expect(throws:(any Error).self) { try Engine.run(["style-edit",current.path,"plain","--out",base.path]) }
    #expect(try Data(contentsOf:base) == original)
    let invalid = dir.appendingPathComponent("invalid.facestyle")
    #expect(throws:StudioError.self) {
        try Engine.run(["style-edit",current.path,"control","blink","nan","--out",invalid.path])
    }
    #expect(!fm.fileExists(atPath:invalid.path))
}

@Test func styleHistoryReplayStandalone() throws {
    let count = ProcessInfo.processInfo.environment["STUDIO_HISTORY_LONG"] == "1" ? 1_000 : 3
    let start = try FaceStyle(project:Project()).encoded()
    for trial in 0..<count {
        var state = UInt64(761+trial)
        func pick(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 32) % limit
        }
        var editor = try FaceStyleHistory(data:start)
        var snapshots = [start]
        var bag = Array(0..<7)
        for step in 0..<50 {
            if step.isMultiple(of:bag.count) {
                for i in stride(from:bag.count-1,through:1,by:-1) { bag.swapAt(i,pick(i+1)) }
            }
            let edit: FaceStyleEdit
            switch bag[step % bag.count] {
            case 0: edit = .language(editor.style.language == "en" ? "ja":"en")
            case 1:
                let prior = Int(editor.style.values["emotion"] ?? 0)
                let index = (prior+1+pick(Engine.emotions.count-1)) % Engine.emotions.count
                edit = .expression(Engine.emotions[index])
            case 2: edit = .control("intensity",Double(step+1)/100)
            case 3:
                let token = FaceStyle.visemes[pick(FaceStyle.visemes.count)]
                let channel = FaceStyle.channels[pick(FaceStyle.channels.count)]
                edit = .pose(viseme:token,channel:channel,weight:Double(step+1)/50)
            case 4:
                var settings = editor.style.gaze ?? GazeSettings()
                settings.dwell = Double(step+10)/100
                edit = .gaze(settings)
            case 5:
                var reaction = ReactionStyle(.startle)
                reaction.decay = Double(step+1)/100
                edit = .reaction(.startle,reaction)
            default:
                edit = .lexicon(emotion:"happy",words:editor.style.emotionLexicons == nil ? EmotionLexicon() : nil)
            }
            guard try editor.apply(edit) else { throw StudioError("No change at trial \(trial) step \(step).") }
            snapshots.append(try editor.style.encoded())
        }
        editor = try FaceStyleHistory(data:editor.encoded())
        guard editor.history.cursor == 50, editor.history.current == snapshots[50] else {
            throw StudioError("Incomplete style history at trial \(trial).")
        }
        for i in (0..<50).reversed() {
            try editor.undo()
            guard editor.history.current == snapshots[i] else { throw StudioError("Undo failed at trial \(trial) step \(i).") }
        }
        editor = try FaceStyleHistory(data:editor.encoded())
        for i in 1...50 {
            try editor.redo()
            guard editor.history.current == snapshots[i] else { throw StudioError("Redo failed at trial \(trial) step \(i).") }
        }
    }
}
