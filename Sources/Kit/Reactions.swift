import Foundation
import FaceRuntime

public enum ReactionKind: String, CaseIterable, Codable, Sendable {
    case startle, flinch, painHit = "pain_hit", exertion, fear, pain, exhaustion
    var index: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }
    var bit: UInt32 { 1 << index }
    public var sustained: Bool { index >= FACE_FEAR }
}

public struct ReactionCue: Codable, Sendable, Equatable {
    public let kind: ReactionKind
    public let time: Double
    public let intensity: Double
    public init(_ kind: ReactionKind, time: Double, intensity: Double) {
        self.kind = kind
        self.time = time
        self.intensity = intensity
    }
    public static let demo: [Self] = [
        .init(.startle, time: 0.025, intensity: 1),
        .init(.fear, time: 0.26, intensity: 0.8),
        .init(.painHit, time: 0.64, intensity: 0.85),
        .init(.pain, time: 0.9, intensity: 0.6),
        .init(.fear, time: 1.2, intensity: 0),
        .init(.pain, time: 1.45, intensity: 0)
    ]
    public static func read(_ data: Data) throws -> [Self] {
        let cues = try JSONDecoder().decode([Self].self, from: data)
        try validate(cues)
        return cues
    }
    static func validate(_ cues: [Self]) throws {
        guard cues.count <= 36_001 else { throw StudioError("Use at most 36,001 reaction cues.") }
        var previous = 0.0
        for cue in cues {
            guard (previous...600).contains(cue.time), (0...1).contains(cue.intensity) else {
                throw StudioError("Use ordered reaction times in 0–600 seconds and intensities in 0–1.")
            }
            previous = cue.time
        }
    }

    public static func validateTimeline(_ cues: [Self], styles: [String: ReactionStyle]) throws {
        try validate(cues)
        var controller = try ReactionController(styles: styles)
        var previousTick = -1.0
        for cue in cues {
            let tick = ceil(cue.time*60)/60
            if previousTick >= 0 && previousTick < tick && previousTick <= cue.time {
                var sample = Pose().values
                try controller.step(at: previousTick, pose: &sample)
            }
            try controller.post(cue)
            previousTick = tick
        }
    }
}

public struct ReactionStyle: Codable, Equatable, Sendable {
    public var pose: [String: Float]
    public var onset, hold, decay, headDip, blinkRate, saccadeRate: Double

    public init(_ kind: ReactionKind) {
        var v = face_reaction_style()
        face_reaction_default(kind.index, &v)
        onset = v.onset
        hold = v.hold
        decay = v.decay
        headDip = v.head_dip
        blinkRate = v.blink_rate
        saccadeRate = v.saccade_rate
        pose = withUnsafeBytes(of: v.pose) { bytes in
            var map: [String: Float] = [:]
            for (i, weight) in bytes.bindMemory(to: Float.self).enumerated() where weight != 0 {
                map[FaceStyle.channels[i]] = weight
            }
            return map
        }
    }
    public static let defaults = Dictionary(uniqueKeysWithValues: ReactionKind.allCases.map {
        ($0.rawValue, ReactionStyle($0))
    })

    func compile() throws -> face_reaction_style {
        var v = face_reaction_style()
        v.onset = onset
        v.hold = hold
        v.decay = decay
        v.head_dip = headDip
        v.blink_rate = blinkRate
        v.saccade_rate = saccadeRate
        try withUnsafeMutableBytes(of: &v.pose) { bytes in
            let weights = bytes.bindMemory(to: Float.self)
            for (name,weight) in pose {
                guard let index = FaceStyle.channels.firstIndex(of: name) else {
                    throw StudioError("Unknown reaction channel \(name).")
                }
                weights[index] = weight
            }
        }
        return v
    }
}

/// A live controller accepts chronological cues. Reinitialize to seek backwards.
public struct ReactionController {
    public enum Contact: Int32 { case open, bilabial, labiodental }
    private var state = face_reactions()
    public var blinkRate: Double { state.blink_rate }
    public var saccadeRate: Double { state.saccade_rate }

    public init(styles: [String: ReactionStyle] = [:]) throws {
        face_reactions_init(&state)
        for (name, style) in styles {
            var native = try style.compile()
            guard let kind = ReactionKind(rawValue: name),
                  face_reaction_configure(&state, kind.index, &native) == 1 else {
                throw StudioError("Invalid reaction style for \(name).")
            }
        }
    }
    public mutating func post(_ cue: ReactionCue) throws {
        let result = cue.kind.sustained
            ? face_set_state_at(&state, cue.kind.index, cue.intensity, cue.time)
            : face_post_reaction(&state, cue.kind.index, cue.intensity, cue.time)
        guard result == 1 else { throw StudioError("Invalid or late reaction, or 64 events already queued.") }
    }
    public mutating func step(at seconds: Double, contact: Contact = .open, pose: inout [Float]) throws {
        guard pose.count == 61, face_reactions_step(&state, seconds, contact.rawValue, &pose) == 1 else {
            throw StudioError("Use 61 pose channels and nondecreasing reaction times.")
        }
    }
}

/// Cache fixed-rate overlays and integrated idle clocks for deterministic random access.
struct ReactionReplay: Sendable {
    struct Frame: Sendable {
        let values: [Float]
        let blinkTime: Double
        let gazeTime: Double
    }
    let frames: [Frame]
    let kinds: [ReactionKind]
    let duration: Double

    init(_ project: Project, lineDuration: Double) throws {
        let cues = project.reactionCues ?? []
        try ReactionCue.validate(cues)
        duration = lineDuration
        let used = Set(cues.filter { $0.intensity > 0 && $0.time < lineDuration }.map(\.kind))
        kinds = ReactionKind.allCases.filter { used.contains($0) }
        guard !used.isEmpty else { frames = []; return }
        var controller = try ReactionController(styles: project.reactionStyles ?? [:])
        var cache = [Frame](), next = 0, last = 0.0, blink = 0.0, gaze = 0.0
        let us = Int((lineDuration*1_000_000).rounded())
        for i in 0...((us*60+999_999)/1_000_000) {
            let t = min(lineDuration,Double(i)/60)
            while next < cues.count && cues[next].time <= t {
                try controller.post(cues[next])
                next += 1
            }
            var values = Pose().values
            try controller.step(at: t, pose: &values)
            blink += (controller.blinkRate-1) * (t-last)
            gaze += (controller.saccadeRate-1) * (t-last)
            cache.append(Frame(values: values, blinkTime: t+blink, gazeTime: t+gaze))
            last = t
        }
        frames = cache
    }
    func sample(at t: Double) -> Frame? {
        guard !frames.isEmpty else { return nil }
        let i = t >= duration-0.0000005 ? frames.count-1 : Int((t*60).rounded())
        return frames[min(i,frames.count-1)]
    }
}
