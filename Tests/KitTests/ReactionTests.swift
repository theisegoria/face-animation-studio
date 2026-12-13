import Foundation
import FaceRuntime
import Testing
@testable import StudioKit

private func silentReactionProject(_ duration: Double = 2) throws -> Project {
    var p = Project()
    p.input = try JSONEncoder().encode(Speech(duration: duration, visemes: [], phonemeTrack: []))
    p["blink"] = 0
    p["head"] = 0
    p["gaze"] = 0
    p["emotion"] = 0
    return p
}

@Test func reactionTimingAndContactMatrix() throws {
    var worstTiming = 0.0
    for kind in ReactionKind.allCases {
        let style = ReactionStyle(kind)
        var p = try silentReactionProject()
        p.reactionCues = [.init(kind,time:0,intensity:1)]
        if kind.sustained { p.reactionCues?.append(.init(kind,time:0.6,intensity:0)) }
        let driver = try Performer(p)
        let channel = try #require(style.pose.keys.sorted().first)
        let index = try #require(FaceStyle.channels.firstIndex(of:channel))
        let peak = try #require(style.pose[channel])
        let frames = Track(driver).frames
        let up = try #require(frames.firstIndex { $0[index] >= peak - 0.000001 })
        let down = try #require(frames.indices.first { $0 > up && frames[$0][index] <= 0.000001 })
        let end = (kind.sustained ? 0.6 : style.onset+style.hold) + style.decay
        worstTiming = max(worstTiming,abs(Double(up)/60-style.onset),abs(Double(down)/60-end))
        for symbol in ["P","B","M","F","V"] {
            let teeth = symbol == "F" || symbol == "V"
            let segment = Segment(viseme:teeth ? "FF" : "PP", start:0, end:1, weight:1)
            let phone = Phoneme(phoneme:symbol,start:0,end:1,stress:"unstressed",source:symbol)
            p.input = try JSONEncoder().encode(Speech(duration:1,visemes:[segment],phonemeTrack:[phone]))
            let performance = try Performer(p)
            let sample = performance.pose(at:Double(up)/60)
            #expect(sample[.mouthClose] == 1 && sample[.jawOpen] == 0 && sample[.tongueOut] == 0)
            if teeth {
                #expect(sample[.mouthRollLower] == 1 && sample[.mouthShrugLower] == 0.8)
            } else {
                #expect(sample[.mouthPressLeft] == 0.85 && sample[.mouthPressRight] == 0.85)
            }
            if kind == .startle {
                #expect(sample[.eyeBlinkLeft] == 1 && sample[.browInnerUp] > 0.8)
                #expect(sample[.mouthStretchLeft] > 0.6 && sample.values[52] > 0.1)
            }
            var live = try ReactionController()
            try live.post(.init(kind,time:0,intensity:1))
            var row = Pose().values
            row[Shape.jawOpen.rawValue] = 1
            row[Shape.tongueOut.rawValue] = 1
            try live.step(at:Double(up)/60,contact:teeth ? .labiodental : .bilabial,pose:&row)
            for slot: Shape in [.jawOpen,.mouthClose,.tongueOut] {
                #expect(row[slot.rawValue] == sample[slot])
            }
            if teeth {
                #expect(row[Shape.mouthRollLower.rawValue] == 1 && row[Shape.mouthShrugLower.rawValue] == 0.8)
            } else {
                #expect(row[Shape.mouthPressLeft.rawValue] == 0.85 && row[Shape.mouthPressRight.rawValue] == 0.85)
            }
        }
    }
    print("Reaction timing · worst edge deviation \(worstTiming*1000) ms · 35 closure combinations")
    #expect(worstTiming <= 1.0/60 + 1e-8)
}

@Test func gradedPainAndOverlappingFear() throws {
    var previous: Float = -1
    for i in 0...10 {
        var p = try silentReactionProject()
        p.reactionCues = [.init(.pain,time:0,intensity:Double(i)/10)]
        let pose = try Performer(p).pose(at:0.3)
        let score = pose[.browDownLeft] + max(pose[.cheekSquintLeft],pose[.eyeSquintLeft])
            + max(pose[.mouthUpperUpLeft],pose[.noseSneerLeft]) + pose[.eyeBlinkLeft]
        #expect(score > previous)
        previous = score
    }
    var controller = try ReactionController()
    try controller.post(.init(.pain,time:0,intensity:0.8))
    try controller.post(.init(.fear,time:0,intensity:1))
    try controller.post(.init(.painHit,time:0,intensity:0.4))
    var x = Pose()
    try controller.step(at:0.15,pose:&x.values)
    #expect(abs(x[.browDownLeft] - 0.76) < 0.00001)
    #expect(x[.eyeWideRight] > 0.9 && x[.eyeSquintLeft] > 0.7)
    #expect(x[.mouthStretchRight] > 0.7 && x[.mouthUpperUpRight] > 0.6)
    #expect(controller.blinkRate == 1.8 && controller.saccadeRate == 1.65)
    var project = try silentReactionProject(12)
    project["gaze"] = 1
    project["blink"] = 30
    let base = try Performer(project)
    project.reactionCues = [.init(.fear,time:0,intensity:1)]
    let fear = try Performer(project)
    #expect(fear.blinks.count > base.blinks.count)
    #expect(fear.pose(at:0.5).values[55] != base.pose(at:0.5).values[55])
}

@Test func reactionReplayMetadataAndStyle() throws {
    var p = try silentReactionProject()
    let legacy = try Track(Performer(p)).encoded()
    p.reactionCues = [.init(.fear,time:0,intensity:0)]
    #expect(try Track(Performer(p)).encoded() == legacy)
    p.reactionCues = ReactionCue.demo
    p.reactionStyles = ReactionStyle.defaults
    p.reactionStyles?["startle"]?.onset = 0.06
    p.reactionStyles?["startle"]?.pose["browInnerUp"] = 0.5
    let style = try FaceStyle(project:p).encoded()
    let applied = try FaceStyle.applying(style,to:Project())
    #expect(applied.reactionStyles == p.reactionStyles && applied.reactionCues == nil)
    #expect(try Project.read(p.encoded()) == p)
    let track = try Track(Performer(p))
    #expect(track.gazeTargets == nil && track.reactionKinds == [.startle,.painHit,.fear,.pain])
    #expect(track.frames[6][Shape.browInnerUp.rawValue] == 0.5)
    let data = try track.encoded()
    #expect(try Track(Performer(p)).encoded() == data)
    #expect(try Track(data).encoded() == data)
    #expect(try JSONDecoder().decode(Track.self,from:JSONEncoder().encode(track)).encoded() == data)
    data.withUnsafeBytes { raw in
        #expect(face_reaction_mask(raw.baseAddress,raw.count) == 53)
        var track = face_track()
        #expect(face_open(&track,raw.baseAddress,raw.count) == 1)
        var out = Pose().values
        #expect(face_eval(&track,0.1,&out) == 1)
        #expect(out[Shape.eyeBlinkLeft.rawValue] == 1)
    }
    var bad = data
    bad[36] = 128
    #expect(throws: StudioError.self) { try Track(bad) }
    bad[36] = 0
    #expect(throws: StudioError.self) { try Track(bad) }
    p.gazeTargets = GazeSnapshot.demo
    let both = try Track(Performer(p))
    #expect(both.gazeTargets == true && both.reactionKinds == track.reactionKinds)
    #expect(try Track(both.encoded()).frames == both.frames)
    p.gazeTargets = nil
    p.reactionCues = nil
    p.reactionStyles = nil
    #expect(p.version == 1)
    #expect(try Track(Performer(p)).encoded() == legacy)
}

@Test func liveStateAndRejectedReactionData() throws {
    var state = face_reactions()
    face_reactions_init(&state)
    #expect(face_set_state(&state,Int32(FACE_FEAR),1) == 1)
    #expect(face_set_state(&state,Int32(FACE_FLINCH),1) == 0)
    #expect(face_post_reaction(&state,Int32(FACE_PAIN),1,0) == 0)
    var pose = Pose().values
    #expect(face_reactions_step(&state,0.2,0,&pose) == 1)
    #expect(state.blink_rate > 1)
    #expect(face_set_state(&state,Int32(FACE_FEAR),0) == 1)
    #expect(face_reactions_step(&state,1,0,&pose) == 1)
    #expect(state.blink_rate == 1)
    #expect(face_reactions_step(&state,0.1,0,&pose) == 0)
    let event = ReactionCue(.startle,time:1,intensity:1)
    #expect(throws: StudioError.self) { try ReactionCue.validateTimeline(Array(repeating:event,count:65),styles:[:]) }
    #expect(throws: StudioError.self) { try ReactionCue.validate([event,.init(.pain,time:0,intensity:1)]) }
    #expect(throws: StudioError.self) { try ReactionCue.validate([.init(.fear,time:0,intensity:2)]) }
    var bad = ReactionStyle(.pain)
    bad.pose["unknown"] = 1
    #expect(throws: StudioError.self) { try ReactionController(styles:["pain":bad]) }
}

@Test func reactiveStreamReproducesClosureFixture() throws {
    let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples")
    var p = Project()
    p.input = try Data(contentsOf:base.appendingPathComponent("Closures.speech-info.json"))
    p.reactionCues = try ReactionCue.read(Data(contentsOf:base.appendingPathComponent("Reactions.json")))
    #expect(p.reactionCues == ReactionCue.demo)
    let performance = try Performer(p)
    let offline = Track(performance)
    var stream = FaceStream(project:p)
    var samples: [FaceStream.Frame] = []
    for i in performance.speech.visemes.indices {
        let v = performance.speech.visemes[i]
        let chunk = Speech(duration:performance.speech.duration,visemes:[v],
                           phonemeTrack:[performance.speech.phonemeTrack[i]])
        let final = i == performance.speech.visemes.count-1
        samples += try stream.append(info:JSONEncoder().encode(chunk),through:v.end,final:final)
    }
    #expect(samples.map(\.values) == offline.frames)
    #expect(stream.finished)
}
