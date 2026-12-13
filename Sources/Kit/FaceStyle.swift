import Foundation

public struct PhoneMarker: Sendable, Identifiable {
    public let symbol: String
    public let stress: String
    public let start: Double
    public let end: Double
    public var id: String { "\(start)-\(end)-\(symbol)" }
    public var stressed: Bool { stress == "primary" || stress == "secondary" }
    public var label: String {
        if stressed { return symbol + (stress == "primary" ? "1" : "2") }
        return symbol
    }
}

public struct FaceStyle: Codable, Sendable, Equatable {
    public static let channels = Array(Track.names.prefix(52))
    public static let visemes = Speech.tokens
    public static let defaults: [String:[Double]] = Dictionary(uniqueKeysWithValues: Speech.tokens.map { token in
        var p = Pose()
        Performer.articulate(&p, token, 1, 1)
        return (token,p.values.prefix(52).map(Double.init))
    })
    public private(set) var version: Int
    public var language: String
    public var values: [String:Double]
    public var poses: [String:[String:Double]]
    /// Version 2 adds controller settings only. World snapshots stay in the project.
    public var emotionLexicons: [String:EmotionLexicon]? { didSet { version = requiredVersion } }
    public var gaze: GazeSettings? { didSet { version = requiredVersion } }
    /// Per-kind envelopes and poses. Timed state and event inputs are kept in the project.
    public var reactions: [String: ReactionStyle]? { didSet { version = requiredVersion } }

    private var requiredVersion: Int {
        emotionLexicons == nil ? (gaze == nil && reactions == nil ? 1 : 2) : 3
    }

    public init(project: Project) {
        gaze = project.gazeSettings
        reactions = project.reactionStyles
        emotionLexicons = project.emotionLexicons
        version = emotionLexicons == nil ? (gaze == nil && reactions == nil ? 1 : 2) : 3
        language = project.language ?? "en"
        values = project.values
        poses = project.poseEdits ?? [:]
    }

    func validate() throws {
        guard version == requiredVersion, ["en","ja"].contains(language) else { throw StudioError("Unknown style version or language.") }
        for (label,words) in emotionLexicons ?? [:] {
            guard Engine.emotions.contains(label) else { throw StudioError("Unknown lexicon emotion.") }
            try words.validate()
        }
        try gaze?.validate()
        if let reactions { _ = try ReactionController(styles: reactions) }
        for (name, value) in values {
            guard let c = Engine.controls.first(where: { $0.key == name }), c.range.contains(value) else {
                throw StudioError("Invalid style control \(name).")
            }
        }
        for (viseme, edits) in poses {
            guard Self.visemes.contains(viseme), edits.allSatisfy({ Self.channels.contains($0.key) && (0...1).contains($0.value) }) else {
                throw StudioError("Invalid pose edits for \(viseme).")
            }
        }
    }

    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Read either a legacy standalone style or the active state of a journal.
    public static func read(_ data: Data) throws -> FaceStyle {
        try FaceStyleHistory(data:data).style
    }

    static func decodeCurrent(_ data: Data) throws -> FaceStyle {
        // A renamed line document must never become a style's before-image.
        let lineKeys: Set<String> = ["input","inputName","speechData","speechName","features",
                                     "gazeTargets","reactionCues","emotionText"]
        guard let fields = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              lineKeys.isDisjoint(with:fields.keys) else {
            throw StudioError("Save a standalone style without dialogue, audio or timed cues.")
        }
        let style = try JSONDecoder().decode(Self.self, from: data)
        try style.validate()
        return style
    }

    public static func applying(_ data: Data, to project: Project) throws -> Project {
        let style = try read(data)
        var next = project
        next.values = style.values
        next.language = style.language
        next.poseEdits = style.poses
        next.gazeSettings = style.gaze
        next.reactionStyles = style.reactions
        next.emotionLexicons = style.emotionLexicons
        if let cues = next.reactionCues {
            try ReactionCue.validateTimeline(cues, styles: next.reactionStyles ?? [:])
        }
        return next
    }
}

/// Playback reads one absolute timestamp per display update. A delayed redraw cannot accumulate drift.
public enum PlaybackClock {
    public static func progress(wallTime: Double, audioTime: Double?, duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        let t = audioTime.flatMap { $0.isFinite ? $0 : nil } ?? wallTime
        guard t.isFinite else { return 0 }
        return min(1,max(0,t/duration))
    }
}
