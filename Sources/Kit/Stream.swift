import Foundation

/// Incremental NPCVoice timing input. Each chunk uses seconds from the beginning of the line.
/// The caller owns the PCM queue and delays speech playback by the look-ahead interval.
///
/// Latency contract: after `append(info:through:)` returns, every 60 Hz sample earlier than
/// `through - lookAhead` has been returned, so the newest returned sample trails `through`
/// by at most `latencyBound`. Returned samples equal the offline bake of the finished line
/// made with the same controls, lexical stress and optional line-wide prosody. After the
/// first chunk supplies that immutable track, work per append depends on the new
/// segments and samples only, not on how much of the line has already arrived.
public struct FaceStream: Sendable {
    /// Timing that must have arrived beyond a sample before it is released, in seconds.
    public static let lookAhead = 0.120
    /// The look-ahead plus one 60 Hz sample interval, in seconds.
    public static let latencyBound = lookAhead + 1.0/60
    public static let channels = Track.names

    public struct Frame: Codable, Sendable, Equatable {
        public let seconds: Double
        public let values: [Float]
    }

    private struct Chunk: Decodable {
        let visemes: [Segment]
        let phonemeTrack: [Phoneme]
        let prosody: [Prosody]?
    }

    private struct Envelope: Decodable {
        let through: Double
        let final: Bool?
        let info: Chunk
    }

    private let project: Project
    private var driver: Performer?
    private var nextFrame = 0
    private var failed = false
    /// End of the timing received so far, in seconds.
    public private(set) var through = 0.0
    /// Time of the newest returned sample. Nil before the first sample.
    public private(set) var newest: Double?
    public private(set) var finished = false

    public init(project: Project = Project()) {
        self.project = Self.parameters(project)
    }

    /// A stream takes only performance controls and never replays an embedded line.
    static func parameters(_ project: Project) -> Project {
        var parameters = Project()
        parameters.values = project.values
        parameters.language = project.language
        parameters.poseEdits = project.poseEdits
        parameters.gazeTargets = project.gazeTargets
        parameters.gazeSettings = project.gazeSettings
        parameters.reactionCues = project.reactionCues
        parameters.reactionStyles = project.reactionStyles
        return parameters
    }

    /// Append a speech-chunk-info JSON payload, releasing stable samples in timestamp order.
    /// Only the first payload may supply a precomputed 50 Hz `prosody` track for the full line.
    /// Pass the end time of received audio, including any trailing silence.
    /// A rejected chunk leaves the stream unchanged, so a corrected chunk can follow.
    public mutating func append(info: Data, through seconds: Double, final: Bool = false) throws -> [Frame] {
        try checkTime(seconds, final: final)
        return try append(JSONDecoder().decode(Chunk.self, from: info), through: seconds, final: final)
    }

    /// Decode the JSONL payload directly, preserving the same floating-point
    /// conversion as the offline reader, including the first chunk's prosody.
    public mutating func append(envelope: Data) throws -> [Frame] {
        let item = try JSONDecoder().decode(Envelope.self, from: envelope)
        try checkTime(item.through, final: item.final ?? false)
        return try append(item.info, through: item.through, final: item.final ?? false)
    }

    private func checkTime(_ seconds: Double, final: Bool) throws {
        guard !finished, !failed, (0.001...600).contains(seconds), seconds >= through,
              seconds > through || final else {
            throw StudioError("Supply increasing end times up to 600 seconds and finish the stream only once.")
        }
    }

    private mutating func append(_ chunk: Chunk, through seconds: Double, final: Bool) throws -> [Frame] {
        guard chunk.visemes.allSatisfy({ $0.start >= through - 0.00001 }),
              chunk.phonemeTrack.allSatisfy({ $0.start >= through - 0.00001 }) else {
            throw StudioError("Late timing data overlaps an earlier chunk.")
        }
        guard driver == nil || chunk.prosody == nil else {
            throw StudioError("Supply the complete prosody track on the first chunk only.")
        }
        var line = try driver ?? Performer(streaming: project, prosody: chunk.prosody)
        try line.checkExtension(visemes: chunk.visemes, phones: chunk.phonemeTrack, through: seconds)
        // Release the stored copy so the growing buffers stay uniquely referenced.
        driver = nil
        do {
            try line.extend(visemes: chunk.visemes, phones: chunk.phonemeTrack, through: seconds, final: final)
        } catch {
            failed = true
            throw error
        }
        var output: [Frame] = []
        while nextFrame < line.count {
            let t = min(Double(nextFrame) / 60, Double(line.microseconds) / 1_000_000)
            // At exactly +120 ms a new segment may start on the next chunk boundary.
            guard final || t + Self.lookAhead < seconds else { break }
            output.append(Frame(seconds: t, values: line.pose(at: t).values))
            nextFrame += 1
        }
        driver = line
        through = seconds
        newest = output.last?.seconds ?? newest
        finished = final
        return output
    }
}

extension FaceStream {
    /// One pass of a complete line through the stream, compared with its offline bake.
    public struct Profile: Sendable, Equatable {
        public let chunks: Int
        public let frames: Int
        /// Longest span of line time covered by one chunk, in seconds.
        public let longestChunk: Double
        /// Largest absolute channel difference from the offline samples. Zero when equal.
        public let largestDifference: Float
        /// Largest gap between `through` and the newest returned sample after an append.
        public let largestHoldBack: Double
        /// Largest gap between a sample's time and the `through` of the append that returned it.
        public let largestWait: Double
        /// Processing seconds per append.
        public let medianAppend: Double
        public let slowestAppend: Double
        public var matchesOffline: Bool { largestDifference == 0 }
    }

    /// Cut a complete speech-info line into chunks of whole segments that each cover about
    /// `chunk` seconds, stream them and compare every sample with the offline bake.
    public static func profile(line data: Data, project: Project = Project(), chunk: Double = 0.1) throws -> Profile {
        try profile(speech: JSONDecoder().decode(Speech.self, from: data), project: project, chunk: chunk)
    }

    fileprivate static func profile(speech line: Speech, project: Project, chunk: Double) throws -> Profile {
        guard chunk.isFinite, (0.005...60).contains(chunk) else { throw StudioError("Use chunks of 0.005–60 seconds.") }
        let expected = try Track(Performer(parameters(project), line: line))

        let lanes = (line.visemes.map(\.start), line.visemes.map(\.end),
                     line.phonemeTrack.map(\.start), line.phonemeTrack.map(\.end))
        // A cut is clean when no segment in either lane starts before it and ends after it.
        func clean(_ t: Double) -> Bool {
            func straddles(_ starts: [Double], _ ends: [Double]) -> Bool {
                var lo = 0, hi = ends.count
                while lo < hi {
                    let mid = (lo + hi)/2
                    if ends[mid] > t { hi = mid } else { lo = mid + 1 }
                }
                return lo < starts.count && starts[lo] < t
            }
            return !straddles(lanes.0, lanes.1) && !straddles(lanes.2, lanes.3)
        }
        let ends = (line.visemes.map(\.end) + line.phonemeTrack.map(\.end)).sorted()
        var cuts = [Double](), cursor = 0, last = 0.0
        while last < line.duration {
            let target = last + chunk
            var cut = line.duration
            if target < line.duration {
                if clean(target) { cut = target } else {
                    while cursor < ends.count, ends[cursor] < target || !clean(ends[cursor]) { cursor += 1 }
                    if cursor < ends.count, ends[cursor] < line.duration { cut = ends[cursor] }
                }
            }
            cuts.append(cut)
            last = cut
        }

        struct Payload: Encodable {
            let visemes: [Segment]
            let phonemeTrack: [Phoneme]
            let prosody: [Prosody]?
        }
        var stream = FaceStream(project: project)
        var v = 0, p = 0, previous = 0.0, frame = 0
        var difference: Float = 0, holdBack = 0.0, wait = 0.0, longest = 0.0
        var times = [Double]()
        let encoder = JSONEncoder()
        for (i, cut) in cuts.enumerated() {
            let final = i == cuts.count - 1
            var vEnd = v, pEnd = p
            while vEnd < line.visemes.count, final || line.visemes[vEnd].end <= cut { vEnd += 1 }
            while pEnd < line.phonemeTrack.count, final || line.phonemeTrack[pEnd].end <= cut { pEnd += 1 }
            let payload = try encoder.encode(Payload(visemes: Array(line.visemes[v..<vEnd]),
                                                      phonemeTrack: Array(line.phonemeTrack[p..<pEnd]),
                                                      prosody: i == 0 ? line.prosody : nil))
            let start = DispatchTime.now().uptimeNanoseconds
            let batch = try stream.append(info: payload, through: cut, final: final)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            longest = max(longest, cut - previous)
            if let newest = stream.newest, !final { holdBack = max(holdBack, cut - newest) }
            for sample in batch {
                guard frame < expected.frames.count, sample.seconds == expected.time(frame) else {
                    throw StudioError("The stream returned a sample the offline bake does not contain.")
                }
                wait = max(wait, cut - sample.seconds)
                for (a, b) in zip(sample.values, expected.frames[frame]) { difference = max(difference, abs(a - b)) }
                frame += 1
            }
            v = vEnd
            p = pEnd
            previous = cut
        }
        guard frame == expected.frames.count else {
            throw StudioError("The stream returned \(frame) of \(expected.frames.count) samples.")
        }
        times.sort()
        return Profile(chunks: cuts.count, frames: frame, longestChunk: longest, largestDifference: difference,
                       largestHoldBack: holdBack, largestWait: wait, medianAppend: times[times.count/2],
                       slowestAppend: times[times.count-1])
    }
}

extension Engine {
    /// Style supplies defaults. Explicit performance flags always take precedence.
    static func performanceDefaults(_ args: [String], end: Int, emotion: String?) throws -> Project {
        var p = Project()
        p["emotion"] = Double(emotions.firstIndex(of: emotion ?? "neutral") ?? 0)
        var seen = Set<String>()
        var seed: UInt16?
        var expression: Int?
        for i in stride(from: 2, to: end, by: 2) {
            guard seen.insert(args[i]).inserted else { throw StudioError("Duplicate option " + args[i]) }
            switch args[i] {
            case "--style":
                p = try FaceStyle.applying(Data(contentsOf: URL(fileURLWithPath: args[i+1])), to: p)
            case "--seed":
                guard let value = UInt16(args[i+1]) else { throw StudioError("The seed must be 0–65,535.") }
                seed = value
            case "--emotion":
                guard let index = emotions.firstIndex(of:args[i+1]) else { throw StudioError(help) }
                expression = index
            default: continue
            }
        }
        if let seed { p["seed"] = Double(seed) }
        if let expression { p["emotion"] = Double(expression) }
        return p
    }

    /// Envelopes keep the upstream speech-chunk-info JSON unmodified in the info field.
    static func streamCommand(_ args: [String]) throws -> String {
        guard args.count >= 2, args.count.isMultiple(of: 2) else { throw StudioError(help) }
        let profile = args[0] == "stream-profile"
        var chunk = 0.1
        let speech = try profile ? JSONDecoder().decode(Speech.self, from: Data(contentsOf: URL(fileURLWithPath: args[1]))) : nil
        var p = try performanceDefaults(args, end: args.count, emotion: speech?.emotion)
        for i in stride(from: 2, to: args.count, by: 2) {
            switch args[i] {
            case "--chunk" where profile:
                guard let seconds = Double(args[i+1]) else { throw StudioError(help) }
                chunk = seconds
            case "--style","--seed","--emotion": continue
            case "--targets":
                p.gazeTargets = try GazeSnapshot.read(Data(contentsOf: URL(fileURLWithPath: args[i+1])))
            case "--reactions":
                p.reactionCues = try ReactionCue.read(Data(contentsOf: URL(fileURLWithPath: args[i+1])))
            default: throw StudioError(help)
            }
        }
        if let speech {
            let result = try FaceStream.profile(speech: speech, project: p, chunk: chunk)
            func ms(_ seconds: Double) -> String { String(format: "%.3f", seconds * 1000) }
            let report = """
            Chunks \(result.chunks), longest \(ms(result.longestChunk)) ms · \(result.frames) samples at 60 Hz
            Largest difference from the offline bake: \(result.largestDifference)
            Held back after an append: at most \(ms(result.largestHoldBack)) ms (bound \(ms(FaceStream.latencyBound)) ms)
            Timing received beyond a sample at release: at most \(ms(result.largestWait)) ms (bound \(ms(FaceStream.lookAhead + result.longestChunk)) ms, the look-ahead plus the longest chunk)
            Processing per append: median \(ms(result.medianAppend)) ms, slowest \(ms(result.slowestAppend)) ms
            """
            // The bounds are reached exactly, so allow for rounding in the subtraction.
            guard result.matchesOffline, result.largestHoldBack <= FaceStream.latencyBound + 1e-9,
                  result.largestWait <= FaceStream.lookAhead + result.longestChunk + 1e-9 else {
                throw StudioError(report + "\nThe stream broke its latency or equality contract.")
            }
            return report
        }
        var stream = FaceStream(project: p)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lineNumber = 0
        func consume(_ line: String) throws {
            lineNumber += 1
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            let batch: [FaceStream.Frame]
            do {
                batch = try stream.append(envelope: Data(line.utf8))
            } catch let error as DecodingError {
                let path: [any CodingKey]
                switch error {
                case .keyNotFound(let key, let context): path = context.codingPath + [key]
                case .typeMismatch(_,let context), .valueNotFound(_,let context), .dataCorrupted(let context):
                    path = context.codingPath
                @unknown default: path = []
                }
                let field = path.map { key in key.intValue.map { "[\($0)]" } ?? "." + key.stringValue }.joined()
                let reason = field.isEmpty ? "Invalid chunk envelope." : "Missing or invalid field \(field.dropFirst())."
                throw StudioError("Line \(lineNumber): \(reason)")
            } catch {
                throw StudioError("Line \(lineNumber): \(error.localizedDescription)")
            }
            var bytes = try encoder.encode(batch)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
        }
        if args[1] == "-" {
            while !stream.finished, let line = readLine() { try consume(line) }
        } else {
            let text = try String(contentsOfFile: args[1], encoding: .utf8)
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) { try consume(String(line)) }
        }
        guard stream.finished else { throw StudioError("The final chunk must set final to true.") }
        return ""
    }
}
