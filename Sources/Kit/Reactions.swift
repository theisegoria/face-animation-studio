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

extension ReactionController: Sendable {}

/// Index of the last 60 Hz sample at or before `seconds`. The comparison matches the one
/// that decides whether a partial line already holds that sample.
func lastTick(atOrBefore seconds: Double) -> Int {
    var k = max(0, Int(seconds*60))
    while k > 0 && Double(k)/60 > seconds { k -= 1 }
    while Double(k+1)/60 <= seconds { k += 1 }
    return k
}

/// Cache fixed-rate overlays and integrated idle clocks for deterministic random access.
/// A stream extends the cache as timing arrives. Samples on the 60 Hz grid never depend
/// on later input, so a partial cache is a prefix of the finished one.
struct ReactionReplay: Sendable {
    struct Frame: Sendable {
        let values: [Float]
        let blinkTime: Double
        let gazeTime: Double
        /// Seconds the idle blink clock has gained on the line clock.
        let blink: Double
    }
    /// Empty until a cue with a nonzero intensity starts inside the line.
    var frames: [Frame] { active ? cache : [] }
    private(set) var kinds: [ReactionKind] = []
    private(set) var duration = 0.0
    private let cues: [ReactionCue]
    private var controller: ReactionController
    private var cache = [Frame](), active = false, next = 0, last = 0.0, blink = 0.0, gaze = 0.0

    init(_ project: Project, lineDuration: Double) throws {
        try self.init(project)
        try extend(to: lineDuration, final: true)
    }

    /// An empty replay for a line whose timing has not arrived yet.
    init(_ project: Project) throws {
        cues = project.reactionCues ?? []
        try ReactionCue.validate(cues)
        controller = try ReactionController(styles: project.reactionStyles ?? [:])
    }

    /// Add the samples up to `lineDuration`. Only a final call adds the sample at a line end
    /// that lies between two ticks.
    mutating func extend(to lineDuration: Double, final: Bool) throws {
        duration = lineDuration
        let used = Set(cues.filter { $0.intensity > 0 && $0.time < lineDuration }.map(\.kind))
        kinds = ReactionKind.allCases.filter { used.contains($0) }
        active = !used.isEmpty
        guard active else { return }
        let us = Int((lineDuration*1_000_000).rounded())
        let count = 1 + (us*60+999_999)/1_000_000
        while cache.count < count {
            let tick = Double(cache.count)/60
            guard final || tick <= lineDuration else { break }
            let t = min(lineDuration,tick)
            while next < cues.count && cues[next].time <= t {
                try controller.post(cues[next])
                next += 1
            }
            var values = Pose().values
            try controller.step(at: t, pose: &values)
            blink += (controller.blinkRate-1) * (t-last)
            gaze += (controller.saccadeRate-1) * (t-last)
            cache.append(Frame(values: values, blinkTime: t+blink, gazeTime: t+gaze, blink: blink))
            last = t
        }
    }
    func sample(at t: Double) -> Frame? {
        guard active, !cache.isEmpty else { return nil }
        let i = t >= duration-0.0000005 ? cache.count-1 : Int((t*60).rounded())
        return cache[min(i,cache.count-1)]
    }
    /// Map a line time onto the idle blink clock, which runs ahead while fear is sustained.
    func blinkClock(_ seconds: Double) -> Double {
        guard active, !cache.isEmpty else { return seconds }
        return seconds + cache[min(cache.count-1,lastTick(atOrBefore: seconds))].blink
    }
}
