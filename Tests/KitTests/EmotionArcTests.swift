import FaceRuntime
import Foundation
import Testing
@testable import StudioKit

private let script = "I really love this.\nI am not happy."

@Test func arcOffAndFallbackPreservePerformance() throws {
    var p = Project()
    let v1 = try Track(Performer(p)).encoded()
    p.emotionText = EmotionText(script, enabled:false)
    #expect(try Track(Performer(p)).encoded() == v1)
    p.emotionText = EmotionText("")
    let empty = try Track(Performer(p))
    #expect(empty.emotionArc?.first?.source == .missingText)
    #expect(try empty.frames == Track(v1).frames)
    p.emotionText = EmotionText("A single sentence.")
    let unaligned = try Track(Performer(p))
    #expect(unaligned.emotionArc?.first?.source == .missingAlignment)
    #expect(try unaligned.frames == Track(v1).frames)
    p.emotionText = nil
    p.reactionCues = [.init(.startle,time:0.1,intensity:1)]
    p.gazeTargets = GazeSnapshot.demo
    let v2 = try Track(Performer(p)).encoded()
    p.emotionText = EmotionText(script,enabled:false)
    #expect(try Track(Performer(p)).encoded() == v2)
    p.emotionText?.enabled = true
    let track = try Track(Performer(p))
    #expect(track.schemaVersion == 3 && track.gazeTargets == true)
    let data = try track.encoded()
    #expect(try Track(data).encoded() == data)
    data.withUnsafeBytes { bytes in
        var handle = face_track()
        #expect(face_open(&handle,bytes.baseAddress,bytes.count) == 1)
        #expect(face_reaction_mask(bytes.baseAddress,bytes.count) != 0)
        var values = [Float](repeating:0,count:61)
        #expect(face_eval(&handle,0.1,&values) == 1)
        #expect(abs(values[0]-track.frames[6][0]) < 1e-5)
    }
    for index in [20,40,47,51,55,56] {
        var broken = data
        broken[index] = 255
        #expect(throws:StudioError.self) { try Track(broken) }
    }
}

@Test func arcDirectionAndAlignment() throws {
    let constructed = [
        "I really love this.\nI am not happy.",
        "I am very excited.\nI am barely smiling.",
        "This is absolutely wonderful.\nI never liked it.",
        "That was extremely good.\nI hardly enjoyed it."
    ]
    let baseline = try Performer(Project())
    var checked = 0, agree = 0
    for text in constructed {
        var p = Project()
        p.emotionText = EmotionText(text)
        let driver = try Performer(p)
        let arc = try #require(driver.emotionArc)
        #expect(arc.count == 2)
        #expect(arc[0].start == 0.08 && arc[0].end == 0.69)
        #expect(arc[1].start == 0.98 && arc[1].end == 1.55)
        #expect(Engine.emotions[driver.emotion] == "happy")
        let mid = EmotionSegment.gain(arc,at:0.835)
        #expect(abs(mid-(arc[0].multiplier+arc[1].multiplier)/2) < 1e-5)
        for (i,segment) in arc.enumerated() {
            if segment.source == .sentimentAndLexicon || segment.source == .sentiment {
                let t = (segment.start + segment.end) / 2
                let expected = baseline.pose(at:t)[.cheekSquintLeft] * segment.multiplier
                #expect(abs(driver.pose(at:t)[.cheekSquintLeft] - expected) < 1e-5)
                checked += 1
                if i == 0 ? segment.multiplier > 1 : segment.multiplier < 1 { agree += 1 }
            } else { #expect(segment.multiplier == 1) }
        }
    }
    print("English arc directions \(agree)/\(checked) scored, \(8-checked) unavailable")
    // The local 8/8 baseline allows a 20% relative regression on supported systems.
    if checked > 0 { #expect(Double(agree)/Double(checked) >= 0.8) }
    var p = Project()
    p.language = "ja"
    p.emotionText = EmotionText("とても嬉しい。\n嬉しくない。")
    let japanese = try #require(Performer(p).emotionArc)
    print("Japanese arc sources \(japanese.map(\.source.rawValue))")
    for s in japanese where s.source == .unsupportedLanguage || s.source == .scoreUnavailable {
        #expect(s.multiplier == 1)
    }
}

@Test func arcProjectStyleAndClosures() throws {
    var p = Project()
    p.emotionText = EmotionText(script)
    p.emotionLexicons = ["happy":EmotionLexicon(intensifiers:["love"],softeners:["not"])]
    #expect(p.version == 3)
    #expect(try Project.read(p.encoded()) == p)
    let style = try FaceStyle(project:p).encoded()
    let copy = try FaceStyle.applying(style,to:Project())
    #expect(copy.emotionText == nil && copy.emotionLexicons == p.emotionLexicons)
    let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Closures.speech-info.json")
    p.input = try Data(contentsOf:url)
    for (i,label) in Engine.emotions.enumerated() {
        p["emotion"] = Double(i)
        let driver = try Performer(p)
        let track = Track(driver)
        #expect(track.emotion == label)
        for t in [0.06,0.38,1.08,1.52] {
            let pose = driver.pose(at:t)
            #expect(pose[.mouthClose] == 1 && pose[.jawOpen] == 0 && pose[.tongueOut] == 0)
            if t == 0.38 { #expect(pose[.mouthRollLower] == 1) }
        }
        let json = try JSONEncoder().encode(track)
        #expect(!String(decoding:json,as:UTF8.self).contains("I really love this"))
        #expect(try JSONDecoder().decode(Track.self,from:json).encoded() == track.encoded())
    }
    p.emotionText = nil
    p.emotionLexicons = nil
    #expect(p.version == 1)
}
