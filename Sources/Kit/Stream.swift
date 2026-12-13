import Foundation

/// Incremental NPCVoice timing input. Each chunk uses seconds from the beginning of the line.
/// The caller owns the PCM queue and delays speech playback by the look-ahead interval.
public struct FaceStream: Sendable {
    public static let lookAhead = 0.120
    public static let channels = Track.names

    public struct Frame: Codable, Sendable, Equatable {
        public let seconds: Double
        public let values: [Float]
    }

    private struct Chunk: Decodable {
        let visemes: [Segment]
        let phonemeTrack: [Phoneme]
    }

    private let project: Project
    private var visemes: [Segment] = []
    private var phones: [Phoneme] = []
    private var nextFrame = 0
    private var through = 0.0
    public private(set) var finished = false

    public init(project: Project = Project()) {
        // A stream takes only performance controls and never replays an embedded line.
        var parameters = Project()
        parameters.values = project.values
        parameters.language = project.language
        parameters.poseEdits = project.poseEdits
        parameters.gazeTargets = project.gazeTargets
        parameters.gazeSettings = project.gazeSettings
        parameters.reactionCues = project.reactionCues
        parameters.reactionStyles = project.reactionStyles
        self.project = parameters
    }

    /// Append a speech-chunk-info JSON payload, releasing stable samples in timestamp order.
    /// Pass the end time of received audio, including any trailing silence.
    public mutating func append(info: Data, through seconds: Double, final: Bool = false) throws -> [Frame] {
        guard !finished, (0.001...600).contains(seconds), seconds >= through,
              seconds > through || final else {
            throw StudioError("Supply increasing end times up to 600 seconds and finish the stream only once.")
        }
        let chunk = try JSONDecoder().decode(Chunk.self, from: info)
        guard chunk.visemes.allSatisfy({ $0.start >= through - 0.00001 }),
              chunk.phonemeTrack.allSatisfy({ $0.start >= through - 0.00001 }) else {
            throw StudioError("Late timing data overlaps an earlier chunk.")
        }
        let line = Speech(duration: seconds, visemes: visemes + chunk.visemes,
                          phonemeTrack: phones + chunk.phonemeTrack)
        let driver = try Performer(project, line: line)
        var output: [Frame] = []
        while nextFrame < driver.count {
            let t = min(Double(nextFrame) / 60, Double(driver.microseconds) / 1_000_000)
            // At exactly +120 ms a new segment may start on the next chunk boundary.
            guard final || t + Self.lookAhead < seconds else { break }
            output.append(Frame(seconds: t, values: driver.pose(at: t).values))
            nextFrame += 1
        }
        visemes = line.visemes
        phones = line.phonemeTrack
        through = seconds
        finished = final
        return output
    }
}

extension Engine {
    /// Envelopes keep the upstream speech-chunk-info JSON unmodified in the info field.
    static func streamCommand(_ args: [String]) throws -> String {
        guard args.count >= 2, args.count.isMultiple(of: 2) else { throw StudioError(help) }
        var p = Project()
        p["emotion"] = 0
        for i in stride(from: 2, to: args.count, by: 2) {
            switch args[i] {
            case "--style":
                p = try FaceStyle.applying(Data(contentsOf: URL(fileURLWithPath: args[i+1])), to: p)
            case "--reactions":
                p.reactionCues = try ReactionCue.read(Data(contentsOf: URL(fileURLWithPath: args[i+1])))
            case "--emotion":
                guard let index = emotions.firstIndex(of: args[i+1]) else { throw StudioError(help) }
                p["emotion"] = Double(index)
            case "--seed":
                guard let value = UInt16(args[i+1]) else { throw StudioError(help) }
                p["seed"] = Double(value)
            default: throw StudioError(help)
            }
        }
        var stream = FaceStream(project: p)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func consume(_ line: String) throws {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            let payload = Data(line.utf8)
            struct Timing: Decodable { let through: Double; let final: Bool? }
            let timing = try JSONDecoder().decode(Timing.self, from: payload)
            guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let info = object["info"] as? [String: Any] else {
                throw StudioError("Expected an info object in the chunk envelope.")
            }
            let data = try JSONSerialization.data(withJSONObject: info)
            let batch = try stream.append(info: data, through: timing.through, final: timing.final ?? false)
            var bytes = try encoder.encode(batch)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
        }
        if args[1] == "-" {
            while !stream.finished, let line = readLine() { try consume(line) }
        } else {
            let text = try String(contentsOfFile: args[1], encoding: .utf8)
            for line in text.split(whereSeparator: \.isNewline) { try consume(String(line)) }
        }
        guard stream.finished else { throw StudioError("The final chunk must set final to true.") }
        return ""
    }
}
