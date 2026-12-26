import Foundation
import FaceRuntime

enum Shape: Int, CaseIterable, Sendable {
    case browDownLeft, browDownRight, browInnerUp, browOuterUpLeft, browOuterUpRight
    case cheekPuff, cheekSquintLeft, cheekSquintRight
    case eyeBlinkLeft, eyeBlinkRight, eyeLookDownLeft, eyeLookDownRight
    case eyeLookInLeft, eyeLookInRight, eyeLookOutLeft, eyeLookOutRight, eyeLookUpLeft, eyeLookUpRight
    case eyeSquintLeft, eyeSquintRight, eyeWideLeft, eyeWideRight
    case jawForward, jawLeft, jawOpen, jawRight
    case mouthClose, mouthDimpleLeft, mouthDimpleRight, mouthFrownLeft, mouthFrownRight, mouthFunnel
    case mouthLeft, mouthLowerDownLeft, mouthLowerDownRight, mouthPressLeft, mouthPressRight
    case mouthPucker, mouthRight, mouthRollLower, mouthRollUpper, mouthShrugLower, mouthShrugUpper
    case mouthSmileLeft, mouthSmileRight, mouthStretchLeft, mouthStretchRight
    case mouthUpperUpLeft, mouthUpperUpRight, noseSneerLeft, noseSneerRight, tongueOut
}

struct Pose {
    var values = [Float](repeating: 0, count: 61)
    subscript(_ shape: Shape) -> Float {
        get { values[shape.rawValue] }
        set { values[shape.rawValue] = newValue }
    }
    mutating func pair(_ shape: Shape, _ value: Float) {
        self[shape] = value
        values[shape.rawValue + 1] = value
    }
}

struct Segment: Codable {
    let viseme: String
    let start: Double
    let end: Double
    let weight: Double
}

struct Phoneme: Codable {
    let phoneme: String
    let start: Double
    let end: Double
    let stress: String
    let source: String
}

struct Speech: Codable {
    var duration: Double
    var visemes: [Segment]
    var phonemeTrack: [Phoneme]
    var emotion: String?
    var prosody: [Prosody]?

    static let tokens = ["sil", "PP", "FF", "TH", "DD", "kk", "CH", "SS", "RR", "aa", "E", "ih", "oh", "ou", "Y"]
    static let demo: Speech = {
        let line: [(String, String, Double)] = [
            ("sil","sil",0.08), ("HH","kk",0.16), ("EH","E",0.34), ("L","DD",0.43),
            ("OW","oh",0.69), ("sp","sil",0.98), ("DH","TH",1.08), ("EH","E",1.31),
            ("R","RR",1.55), ("sil","sil",1.94)
        ]
        var phones = [Phoneme](), mouth = [Segment]()
        var t = 0.0
        for (p, v, end) in line {
            let stress = p == "EH" || p == "OW" ? "primary" : "unstressed"
            phones.append(Phoneme(phoneme: p, start: t, end: end, stress: stress, source: p))
            mouth.append(Segment(viseme: v, start: t, end: end, weight: 1))
            t = end
        }
        return Speech(duration: t, visemes: mouth, phonemeTrack: phones)
    }()

    func validate() throws {
        try Self.validateProsody(prosody)
        try Self.validate(visemes: visemes, phones: phonemeTrack, after: (0, 0), held: (0, 0), duration: duration)
        if let emotion, !Engine.emotions.contains(emotion) { throw StudioError("Unknown emotion \(emotion).") }
    }

    static func validateProsody(_ prosody: [Prosody]?) throws {
        guard (prosody?.count ?? 0) <= 30_001 else { throw StudioError(Self.limits) }
        for frame in prosody ?? [] where !(0...1).contains(frame.energy) || !(0...1000).contains(frame.pitchHz) {
            throw StudioError("Prosody requires normalized energy and pitch in Hz.")
        }
    }

    private static let limits = "Use a line of 1 ms to 10 minutes and at most 50,000 segments per lane."

    /// Check segments that continue two lanes already holding `held` segments ending at `after`.
    static func validate(visemes: [Segment], phones: [Phoneme], after: (viseme: Double, phone: Double),
                         held: (visemes: Int, phones: Int), duration: Double) throws {
        guard (0.001...600).contains(duration), held.visemes + visemes.count <= 50_000,
              held.phones + phones.count <= 50_000 else { throw StudioError(limits) }
        func validateSegment(_ start: Double, _ end: Double, _ previous: Double) throws {
            guard start >= 0, start >= previous - 0.00001, end >= start, end <= duration + 0.0001 else {
                throw StudioError("Segments must be ordered, non-overlapping and inside the line.")
            }
        }
        var previous = after.viseme
        for v in visemes {
            try validateSegment(v.start, v.end, previous)
            guard Self.tokens.contains(v.viseme), (0...1).contains(v.weight) else {
                throw StudioError("Invalid viseme or weight at \(v.start) s.")
            }
            previous = v.end
        }
        previous = after.phone
        for p in phones {
            try validateSegment(p.start, p.end, previous)
            previous = p.end
        }
    }
}

public enum Engine {
    public static let emotions = [
        "neutral", "happy", "sad", "angry", "fear", "surprise", "disgust", "contempt",
        "pain", "exertion", "concentration", "fatigue"
    ]
    public static let controls = [
        Control("emotion", "Emotion index", 0...11, 1, 1),
        Control("intensity", "Expression", 0...1, 0.65),
        Control("jaw", "Jaw activity", 0...2, 1),
        Control("lip", "Lip activity", 0...2, 1),
        Control("blink", "Blinks / minute", 0...60, 17, 1),
        Control("gaze", "Gaze variation", 0...1, 0.6),
        Control("head", "Head motion", 0...1, 0.7),
        Control("seed", "Seed", 0...65535, 42, 1)
    ]
    public static let modes = ["Stage", "Visemes", "Channels"]
    public static let inputExtensions = ["json"]
    public static let outputExtension = "facetrack"
    public static let help = """
      bake <speech-info.json> [--arc-text <sentences.txt>] [--arc-language en|ja] [--emotion <name>] [--seed <number>] [--audio <mono-24k.wav>] [--targets <timeline.json>] [--reactions <events.json>] [--style <settings.facestyle>] --out <line.facetrack>
      stream <chunks.jsonl|-> [--emotion <name>] [--seed <number>] [--targets <timeline.json>] [--reactions <events.json>] [--style <settings.facestyle>]
      stream-profile <speech-info.json> [--chunk <seconds>] [--emotion <name>] [--seed <number>] [--targets <timeline.json>] [--reactions <events.json>] [--style <settings.facestyle>]
      \(GazeCommand.usage)
      \(KanaTiming.usage)
      inspect <line.facetrack>
      convert <line.facetrack> --out <line.json|line.csv|line.gltf|line.glb>
      rig-info <head.gltf|head.glb>
      contact-profile <S11.glb> --out <new.facefit>
      convert <line.facetrack|line.json> --rig <head.gltf|head.glb> [--lip-contact source|fitted] [--blink-contact source|fitted] --out <new.gltf|new.glb>
      bake <speech-info.json> [options] --rig <head.gltf|head.glb> [--lip-contact source|fitted] [--blink-contact source|fitted] --out <new.gltf|new.glb>
      The default is source. Fitted lip contact requires the bundled S11.glb.
      \(FaceStyleHistory.usage)
      Emotions in order: \(emotions.joined(separator: ", ")).
    """
}

struct Performer {
    private(set) var speech: Speech
    let project: Project
    let emotion: Int
    let seed: UInt32
    private(set) var blinks = [Double]()
    private(set) var emotionArc: [EmotionSegment]?
    private(set) var gazeReplay: GazeReplay
    private(set) var reactions: ReactionReplay
    /// Pauses longer than 150 ms on the idle blink clock, and the blink scheduler's position.
    private var pauses = [(start: Double, end: Double)]()
    private var scanned = 0, blinkPause = 0, blinkTarget = 0.0
    var microseconds: Int { Int((speech.duration * 1_000_000).rounded()) }
    var count: Int { 1 + (microseconds * 60 + 999_999) / 1_000_000 }

    init(_ project: Project) throws {
        var line = try project.input.map { try JSONDecoder().decode(Speech.self, from: $0) } ?? Speech.demo
        if let features = project.features { line.prosody = features }
        try self.init(project, line: line)
    }

    init(_ project: Project, line: Speech) throws {
        try Self.check(project)
        try line.validate()
        try self.init(checked: project)
        speech = line
        try gazeReplay.extend(to: microseconds, final: true)
        emotionArc = try EmotionSegment.analyse(project,line:line,label:Engine.emotions[emotion])
        try reactions.extend(to: line.duration, final: true)
        scheduleBlinks(final: true)
    }

    /// A line that grows as timing arrives. Every sample earlier than the received end time
    /// minus `FaceStream.lookAhead` already equals the sample of the finished line.
    init(streaming project: Project, prosody: [Prosody]? = nil) throws {
        try Self.check(project)
        try Speech.validateProsody(prosody)
        try self.init(checked: project)
        speech.prosody = prosody
    }

    private static func check(_ project: Project) throws {
        for c in Engine.controls where !c.range.contains(project[c.key]) {
            throw StudioError("Out of range: \(c.title)")
        }
        try FaceStyle(project: project).validate()
    }

    private init(checked project: Project) throws {
        self.project = project
        speech = Speech(duration: 0, visemes: [], phonemeTrack: [])
        seed = UInt32(project["seed"].rounded())
        emotion = Int(project["emotion"].rounded())
        gazeReplay = try GazeReplay(project.gazeTargets ?? [], seed: seed, settings: project.gazeSettings ?? .init())
        reactions = try ReactionReplay(project)
        if project["blink"] > 0 {
            let period = 60 / project["blink"]
            blinkTarget = period * (0.25 + 0.3 * Self.random(seed, 0))
        }
    }

    /// Reject segments that cannot continue the line. Nothing changes when this throws.
    func checkExtension(visemes: [Segment], phones: [Phoneme], through seconds: Double) throws {
        try Speech.validate(visemes: visemes, phones: phones,
                            after: (speech.visemes.last?.end ?? 0, speech.phonemeTrack.last?.end ?? 0),
                            held: (speech.visemes.count, speech.phonemeTrack.count), duration: seconds)
    }

    /// Append checked segments and move the line end to `seconds`. The work is proportional
    /// to the new segments and samples, not to the length of the line so far.
    mutating func extend(visemes: [Segment], phones: [Phoneme], through seconds: Double, final: Bool) throws {
        speech.visemes.append(contentsOf: visemes)
        speech.phonemeTrack.append(contentsOf: phones)
        speech.duration = seconds
        try gazeReplay.extend(to: microseconds, final: final)
        try reactions.extend(to: seconds, final: final)
        scheduleBlinks(final: final)
    }

    /// Blink times live on the idle blink clock, which sustained fear runs faster than the
    /// line. Pauses are mapped onto that clock so a blink still lands in its pause. A blink
    /// is fixed once every pause that could move it has arrived, at least 45 ms of line
    /// time before the first sample it can affect is released by a stream.
    private mutating func scheduleBlinks(final: Bool) {
        guard project["blink"] > 0 else { return }
        let period = 60 / project["blink"]
        while scanned < speech.visemes.count {
            let v = speech.visemes[scanned]
            if v.viseme == "sil" && v.end - v.start > 0.15 {
                pauses.append((reactions.blinkClock(v.start), reactions.blinkClock(v.end)))
            }
            scanned += 1
        }
        let horizon = final ? reactions.frames.last?.blinkTime ?? speech.duration : .infinity
        let known = reactions.blinkClock(speech.duration)
        while blinkTarget < horizon, final || blinkTarget + 0.04 < known {
            // Combine the 75 ms blink lead with at most 40 ms of pause anticipation.
            // Later chunks must never change an already emitted sample.
            while blinkPause < pauses.count, pauses[blinkPause].end < blinkTarget + 0.075 { blinkPause += 1 }
            var next = blinkTarget
            if blinkPause < pauses.count, pauses[blinkPause].start <= blinkTarget + 0.04 {
                next = max(pauses[blinkPause].start + 0.075, blinkTarget)
            }
            blinks.append(next)
            blinkTarget = next + period * (0.7 + 0.6 * Self.random(seed, blinks.count))
        }
    }

    private static func random(_ seed: UInt32, _ id: Int) -> Double {
        var x = seed &+ UInt32(truncatingIfNeeded: id) &* 0x9e3779b9
        x = (x ^ (x >> 16)) &* 0x7feb352d
        x = (x ^ (x >> 15)) &* 0x846ca68b
        return Double(x ^ (x >> 16)) / Double(UInt32.max)
    }

    private func expression(_ pose: inout Pose, intensity v: Float) {
        switch emotion {
        case 1: pose.pair(.mouthSmileLeft, v); pose.pair(.cheekSquintLeft, v * 0.48)
        case 2: pose.pair(.mouthFrownLeft, v); pose[.browInnerUp] = v * 0.7
        case 3: pose.pair(.browDownLeft, v); pose.pair(.mouthPressLeft, v * 0.5)
        case 4: pose[.browInnerUp] = v; pose.pair(.eyeWideLeft, v); pose.pair(.mouthStretchLeft, v * 0.5)
        case 5: pose.pair(.browOuterUpLeft, v); pose.pair(.eyeWideLeft, v); pose[.jawOpen] = v * 0.22
        case 6: pose.pair(.noseSneerLeft, v); pose.pair(.mouthUpperUpLeft, v * 0.55)
        case 7: pose[.mouthDimpleLeft] = v; pose[.mouthSmileLeft] = v * 0.6; pose[.browOuterUpLeft] = v
        case 8: pose.pair(.eyeSquintLeft, v); pose[.browInnerUp] = v; pose.pair(.mouthFrownLeft, v * 0.6)
        case 9: pose.pair(.browDownLeft, v * 0.6); pose.pair(.eyeSquintLeft, v * 0.4); pose[.jawOpen] = v * 0.22
        case 10: pose.pair(.browDownLeft, v * 0.6); pose.pair(.eyeSquintLeft, v * 0.5)
        case 11: pose.pair(.eyeBlinkLeft, v * 0.34); pose.pair(.mouthFrownLeft, v * 0.3)
        default: break
        }
    }

    static func articulate(_ pose: inout Pose, _ v: String, _ w: Float, _ jaw: Float) {
        func spread(_ amount: Float) {
            pose[.mouthStretchLeft] += amount * w
            pose[.mouthStretchRight] += amount * w
        }
        switch v {
        case "PP": pose[.mouthClose] += w; pose[.mouthPressLeft] += w*0.55; pose[.mouthPressRight] += w*0.55
        case "FF": pose[.mouthRollLower] += w; pose[.mouthShrugLower] += w*0.75
        case "TH": pose[.tongueOut] += w*0.35; pose[.jawOpen] += jaw*0.16
        case "DD": pose[.jawOpen] += jaw*0.22; spread(0.22)
        case "kk": pose[.jawOpen] += jaw*0.34
        case "CH": pose[.mouthFunnel] += w*0.62; pose[.jawOpen] += jaw*0.16
        case "SS": spread(0.42); pose[.jawOpen] += jaw*0.09
        case "RR": pose[.mouthPucker] += w*0.45; pose[.jawOpen] += jaw*0.22
        case "aa": pose[.jawOpen] += jaw*0.89; pose[.mouthLowerDownLeft] += w*0.35; pose[.mouthLowerDownRight] += w*0.35
        case "E": spread(0.65); pose[.jawOpen] += jaw*0.51
        case "ih": spread(0.5); pose[.jawOpen] += jaw*0.31
        case "oh": pose[.mouthFunnel] += w*0.87; pose[.mouthPucker] += w*0.35; pose[.jawOpen] += jaw*0.66
        case "ou": pose[.mouthPucker] += w*0.92; pose[.jawOpen] += jaw*0.24
        case "Y": pose[.mouthPucker] += w*0.19; pose[.jawOpen] += jaw*0.29; spread(0.2)
        default: break
        }
    }

    func pose(at seconds: Double) -> Pose {
        let t = max(0, min(speech.duration, seconds))
        var pose = Pose()
        let seedPhase = Self.random(seed, 7) * 2 * .pi
        let breath = Float(sin(3.5*t + seedPhase))
        var strength = Float(project["intensity"]) * (0.97 + 0.03 * breath)
        if let emotionArc { strength *= EmotionSegment.gain(emotionArc,at:t) }
        expression(&pose, intensity: strength)
        // The quantized track can extend a fraction of a microsecond past
        // raw speech. Keep its terminal overlay distinct from the prior tick.
        let overlayTime = max(0,seconds)
        let reaction = reactions.sample(at:overlayTime)
        if let reaction {
            for i in 0..<52 { pose.values[i] = max(pose.values[i], reaction.values[i]) }
        }
        var accent: Float = 0, closure = ""
        let start = speech.phonemeTrack.lowerBound { $0.end > t - 0.12 }
        for phone in speech.phonemeTrack[start...] {
            if phone.start > t + 0.12 { break }
            let d = max(0, max(phone.start-t, t-phone.end))
            if phone.stress == "primary" || phone.stress == "secondary" {
                accent = max(accent, Float(exp(-26*d)) * (phone.stress == "primary" ? 0.72 : 0.38))
            }
            if phone.start <= t, t < phone.end {
                if ["P","B","M"].contains(phone.phoneme) { closure = "PP" }
                if ["F","V"].contains(phone.phoneme) { closure = "FF" }
            }
        }
        if let stats = speech.prosody, !stats.isEmpty {
            let x = t * 50, i = min(stats.count-1, Int(x)), j = min(stats.count-1, i+1)
            let s = Float(x - floor(x))
            accent = 0.2 * accent + 0.8 * (stats[i].accent * (1-s) + stats[j].accent * s)
        }
        pose[.browInnerUp] += accent * 0.32
        pose[.browOuterUpLeft] += accent * 0.21
        pose[.browOuterUpRight] += accent * 0.21
        let blinkTime = reaction?.blinkTime ?? t
        let blinkIndex = blinks.lowerBound { $0 >= blinkTime-0.075 }
        if blinkIndex < blinks.count {
            let distance = abs(blinkTime - blinks[blinkIndex])
            if distance < 0.075 {
                pose.pair(.eyeBlinkLeft, max(pose[.eyeBlinkLeft], Float(0.5+0.5*cos(.pi*distance/0.075))))
            }
        }
        let vStart = speech.visemes.lowerBound { $0.end > t - 0.12 }
        var contributions = [(String, Float)]()
        var sum: Float = 0
        for segment in speech.visemes[vStart...] {
            if segment.start > t + 0.12 { break }
            let distance = max(0, max(segment.start - t, t - segment.end))
            let decay = segment.start > t ? 27.0 : 35.0
            let dominance = Float(exp(-distance * decay) * segment.weight)
            sum += dominance
            contributions.append((segment.viseme, dominance))
            if closure.isEmpty, segment.start <= t, t < segment.end, ["PP","FF"].contains(segment.viseme) {
                closure = segment.viseme
            }
        }
        for (v, weight) in contributions {
            let w = weight / max(1, sum)
            let lip = w * Float(project["lip"])
            let jaw = w * Float(project["jaw"])
            if let edits = project.poseEdits?[v], !edits.isEmpty {
                var contribution = Pose()
                Self.articulate(&contribution, v, lip, jaw)
                for (name, value) in edits {
                    if let i = FaceStyle.channels.firstIndex(of: name) {
                        contribution.values[i] = Float(value) * (i == Shape.jawOpen.rawValue ? jaw : lip)
                    }
                }
                for i in 0..<52 { pose.values[i] += contribution.values[i] }
            } else {
                Self.articulate(&pose, v, lip, jaw)
            }
        }
        // Contacts override anticipatory blending and emotion at the source time.
        if !closure.isEmpty {
            pose[.mouthClose] = 1
            pose[.jawOpen] = 0
            pose[.tongueOut] = 0
            if closure == "FF" { pose[.mouthRollLower] = 1; pose[.mouthShrugLower] = 0.8 }
            else { pose.pair(.mouthPressLeft, 0.85) }
        }
        let head = Float(project["head"])
        pose.values[52] = head * (0.05 * breath - accent * 0.095)
        pose.values[53] = head * 0.11 * Float(sin(t*2.8 + seedPhase))
        pose.values[54] = head * Float(cos(t*1.9 + seedPhase)) * 0.048
        let period = (reaction?.gazeTime ?? t) / 0.62
        let f = min(1, (period - floor(period)) * 7)
        let ease = f * f * (3-2*f)
        func aim(_ base: Int) -> Float {
            let a = Self.random(seed, base + Int(period))
            let b = Self.random(seed, base + Int(period) + 1)
            return Float((a + (b-a)*ease - 0.5) * 2 * project["gaze"])
        }
        let x = aim(1024), y = aim(4096)
        pose.pair(y > 0 ? .eyeLookUpLeft : .eyeLookDownLeft, abs(y)*0.5)
        pose[x > 0 ? .eyeLookOutLeft : .eyeLookInLeft] = abs(x)*0.6
        pose[x > 0 ? .eyeLookInRight : .eyeLookOutRight] = abs(x)*0.6
        for i in [55,58] {
            let dx = x * 0.32 + (i == 55 ? -0.015 : 0.015), dy = y * 0.21
            let norm = sqrt(1 + dx*dx + dy*dy)
            pose.values[i] = dx/norm; pose.values[i+1] = dy/norm; pose.values[i+2] = 1/norm
        }
        gazeReplay.apply(at:overlayTime, to:&pose)
        if let reaction, reaction.values[52] > 0 {
            pose.values[52] = min(.pi, pose.values[52]+reaction.values[52])
        }
        for i in 0..<52 { pose.values[i] = min(1, max(0, pose.values[i])) }
        return pose
    }
}

private extension Array {
    func lowerBound(_ test: (Element) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi)/2
            if test(self[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
