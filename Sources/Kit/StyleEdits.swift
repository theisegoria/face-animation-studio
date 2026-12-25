import Foundation

/// Changes affect a reusable style only. Dialogue, timing and audio belong to Project.
public enum FaceStyleEdit: Sendable {
    case language(String)
    case expression(String)
    case control(String, Double)
    case pose(viseme: String, channel: String, weight: Double?)
    case gaze(GazeSettings?)
    case reaction(ReactionKind, ReactionStyle?)
    case lexicon(emotion: String, words: EmotionLexicon?)

    fileprivate func modify(_ style: inout FaceStyle) throws -> (String,[String:String]) {
        switch self {
        case .language(let code):
            style.language = code
            return ("Set language",["language":code])
        case .expression(let emotion):
            guard let index = Engine.emotions.firstIndex(of:emotion) else {
                throw StudioError("Unknown expression \(emotion).")
            }
            style.values["emotion"] = Double(index)
            return ("Set expression",["emotion":emotion])
        case .control(let name,let value):
            if ["emotion","seed"].contains(name), value.rounded() != value {
                throw StudioError("Use a whole number for \(name).")
            }
            style.values[name] = value
            return ("Adjust \(name)",["control":name,"value":String(value)])
        case .pose(let viseme,let channel,let weight):
            guard FaceStyle.visemes.contains(viseme), FaceStyle.channels.contains(channel) else {
                throw StudioError("Unknown viseme or channel.")
            }
            var row = style.poses[viseme] ?? [:]
            row[channel] = weight
            style.poses[viseme] = row.isEmpty ? nil : row
            return (weight == nil ? "Reset viseme channel" : "Edit viseme channel",
                    ["viseme":viseme,"channel":channel])
        case .gaze(let settings):
            style.gaze = settings
            return (settings == nil ? "Reset gaze" : "Adjust gaze",[:])
        case .reaction(let kind,let settings):
            var reactions = style.reactions ?? [:]
            reactions[kind.rawValue] = settings
            style.reactions = reactions.isEmpty ? nil : reactions
            return (settings == nil ? "Reset reaction" : "Edit reaction",["kind":kind.rawValue])
        case .lexicon(let emotion,let words):
            guard Engine.emotions.contains(emotion) else { throw StudioError("Unknown expression \(emotion).") }
            var lexicons = style.emotionLexicons ?? [:]
            lexicons[emotion] = words
            style.emotionLexicons = lexicons.isEmpty ? nil : lexicons
            return (words == nil ? "Reset lexicon" : "Edit lexicon",["emotion":emotion])
        }
    }
}

/// The stored states are exact plain .facestyle bytes. Enrol on the first
/// changed edit so loading and saving an untouched legacy file is lossless.
public struct FaceStyleHistory: Sendable, Equatable {
    public private(set) var style: FaceStyle
    public private(set) var history: HistoryTimeline

    public init(data: Data) throws {
        let timeline = try HistoryTimeline(data:data,tool:Studio.cli)
        style = try FaceStyle.decodeCurrent(timeline.current)
        history = timeline
    }

    public init(style: FaceStyle) throws {
        try self.init(data:style.encoded())
    }

    @discardableResult
    public mutating func apply(_ edit: FaceStyleEdit) throws -> Bool {
        var candidate = style
        let (name,params) = try edit.modify(&candidate)
        guard candidate != style else { return false }
        let data = try candidate.encoded()
        var next = history
        next.enable()
        try next.record(data,op:name,params:params)
        style = candidate
        history = next
        return true
    }

    public mutating func undo() throws {
        var next = history
        try next.undo()
        style = try FaceStyle.decodeCurrent(next.current)
        history = next
    }

    public mutating func redo() throws {
        var next = history
        try next.redo()
        style = try FaceStyle.decodeCurrent(next.current)
        history = next
    }

    public func encoded() throws -> Data { try history.encoded() }
}

extension FaceStyle {
    /// The editor may refresh an existing style after the save panel confirms replacement.
    /// Keep that file's own history and references, including exact no-op saves.
    public func save(to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "facestyle" else {
            throw StudioError("Choose a .facestyle output file.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            try encoded().write(to: url, options: .withoutOverwriting)
            return
        }
        let original = try HistoryTimeline.file(url)
        let previous = try FaceStyleHistory(data: original)
        var timeline = previous.history
        guard timeline.warnings.isEmpty else {
            throw StudioError("This style has incomplete history. Save a new copy instead.")
        }
        guard previous.style != self else { return }
        try timeline.record(encoded(), op: "Save Style")
        let bytes = try timeline.encoded()
        guard try HistoryTimeline.file(url) == original else {
            throw StudioError("The style changed while saving. Reopen it and retry.")
        }
        try bytes.write(to: url, options: .atomic)
    }
}

extension FaceStyleHistory {
    public static let usage = """
    style-edit new --out <base.facestyle>
      style-edit <input.facestyle> <edit> --out <new.facestyle>
        language en|ja | expression NAME | control KEY VALUE | pose VISEME CHANNEL VALUE|default
        gaze KEY VALUE | reaction KIND KEY VALUE | reaction-pose KIND CHANNEL VALUE
        lexicon EMOTION intensifiers|softeners WORD... | reset gaze|reaction KIND|lexicon EMOTION | plain
    """

    public static func run(_ args: [String]) throws -> String {
        guard args.count >= 3, args.firstIndex(of:"--out") == args.count-2,
              let destination = args.last, !destination.isEmpty else { throw StudioError(usage) }
        let output = URL(fileURLWithPath:destination)
        guard output.pathExtension.lowercased() == "facestyle" else {
            throw StudioError("Choose a .facestyle output file.")
        }
        let bytes: Data
        if args[0] == "new", args.count == 3 {
            bytes = try FaceStyle(project:Project()).encoded()
        } else {
            let source = URL(fileURLWithPath:args[0])
            guard source.pathExtension.lowercased() == "facestyle", args.count >= 4 else {
                throw StudioError(usage)
            }
            var editor = try Self(data:HistoryTimeline.file(source))
            for warning in editor.history.warnings {
                FileHandle.standardError.write(Data((warning+"\n").utf8))
            }
            let fields = Array(args.dropFirst().dropLast(2))
            if fields == ["plain"] {
                bytes = try editor.style.encoded()
            } else {
                let edit = try editor.parse(fields)
                try editor.apply(edit)
                bytes = try editor.encoded()
            }
        }
        try bytes.write(to:output,options:.withoutOverwriting)
        return "Wrote \(output.lastPathComponent)."
    }

    private func parse(_ args: [String]) throws -> FaceStyleEdit {
        func number(_ raw: String) throws -> Double {
            guard let value = Double(raw), value.isFinite else { throw StudioError("Expected a finite number.") }
            return value
        }
        func kind(_ name: String) throws -> ReactionKind {
            guard let kind = ReactionKind(rawValue:name) else { throw StudioError("Unknown reaction \(name).") }
            return kind
        }
        switch (args[0],args.count) {
        case ("language",2): return .language(args[1])
        case ("expression",2): return .expression(args[1])
        case ("control",3): return .control(args[1],try number(args[2]))
        case ("pose",4):
            return .pose(viseme:args[1],channel:args[2],weight:args[3] == "default" ? nil : try number(args[3]))
        case ("gaze",3):
            let keys: [String:WritableKeyPath<GazeSettings,Double>] = [
                "pursuit":\.pursuit,"catchUp":\.catchUp,"headThreshold":\.headThreshold,"eyeLimit":\.eyeLimit,
                "dwell":\.dwell,"glanceProbability":\.glanceProbability,"salienceWeight":\.salienceWeight,
                "baseDuration":\.baseDuration,"peakSpeed":\.peakSpeed
            ]
            guard let key = keys[args[1]] else { throw StudioError("Unknown gaze control \(args[1]).") }
            var gaze = style.gaze ?? GazeSettings()
            gaze[keyPath:key] = try number(args[2])
            return .gaze(gaze)
        case ("reaction",4), ("reaction-pose",4):
            let target = try kind(args[1])
            var settings = style.reactions?[args[1]] ?? ReactionStyle(target)
            let value = try number(args[3])
            if args[0] == "reaction-pose" {
                guard (0...1).contains(value) else { throw StudioError("Reaction weights must be in 0–1.") }
                settings.pose[args[2]] = Float(value)
            } else {
                let keys: [String:WritableKeyPath<ReactionStyle,Double>] = [
                    "onset":\.onset,"hold":\.hold,"decay":\.decay,"headDip":\.headDip,
                    "blinkRate":\.blinkRate,"saccadeRate":\.saccadeRate
                ]
                guard let key = keys[args[2]] else { throw StudioError("Unknown reaction control \(args[2]).") }
                settings[keyPath:key] = value
            }
            return .reaction(target,settings)
        case ("lexicon",4...):
            var words = style.emotionLexicons?[args[1]] ?? .standard(for:style.language)
            switch args[2] {
            case "intensifiers": words.intensifiers = Array(args.dropFirst(3))
            case "softeners": words.softeners = Array(args.dropFirst(3))
            default: throw StudioError(Self.usage)
            }
            return .lexicon(emotion:args[1],words:words)
        case ("reset",2) where args[1] == "gaze": return .gaze(nil)
        case ("reset",3) where args[1] == "reaction": return .reaction(try kind(args[2]),nil)
        case ("reset",3) where args[1] == "lexicon": return .lexicon(emotion:args[2],words:nil)
        default: throw StudioError(Self.usage)
        }
    }
}
