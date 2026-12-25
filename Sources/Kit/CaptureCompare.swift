import Foundation
import simd
import CompanionFormat

/// How far a procedural bake is from a captured take of the same line.
public struct CaptureComparison: Sendable, Equatable {
    /// Root-mean-square differences over the time both tracks cover, at zero offset.
    public var jawMouth = 0.0, brows = 0.0, eyesLids = 0.0
    /// Radians, over the three head angles.
    public var head = 0.0
    /// Degrees between the two gaze directions, over both eyes.
    public var gazeDegrees = 0.0
    /// Seconds to move the bake so that jaw and mouth agree best. Positive: the bake is late.
    public var offset = 0.0
    /// The jaw and mouth difference at `offset`.
    public var jawMouthAtOffset = 0.0
    /// Seconds compared, and the lengths of the two tracks.
    public var compared = 0.0, captureDuration = 0.0, bakeDuration = 0.0

    public var lines: [String] {
        let ms = (offset * 1000).rounded()
        let direction = ms == 0 ? "the bake is in step with the capture" : ms > 0 ? "the bake is late" : "the bake is early"
        return [String(format: "Compared %.3f s (capture %.3f s, bake %.3f s)", compared, captureDuration, bakeDuration),
                String(format: "Jaw and mouth RMS: %.4f", jawMouth),
                String(format: "Brows RMS: %.4f", brows),
                String(format: "Eyes and lids RMS: %.4f", eyesLids),
                String(format: "Head RMS: %.4f rad", head),
                String(format: "Gaze RMS: %.2f°", gazeDegrees),
                String(format: "Offset: %+.0f ms (%@), jaw and mouth RMS there %.4f", ms, direction, jawMouthAtOffset)]
    }

    /// Name, value, unit for each `studio.bench` record.
    var metrics: [(String, Double, String)] {
        [("jawMouthRMS", jawMouth, "coefficient"), ("browsRMS", brows, "coefficient"), ("eyesLidsRMS", eyesLids, "coefficient"),
         ("headRMS", head, "rad"), ("gazeRMS", gazeDegrees, "deg"), ("absoluteOffset", abs(offset) * 1000, "ms"),
         ("jawMouthRMSAtOffset", jawMouthAtOffset, "coefficient")]
    }
}

public enum CaptureCompare {
    static let gate = "capture-compare"
    /// The search for the best offset covers ±200 ms in quarter-frame steps.
    static let reach = 0.2, step = 1.0 / 240

    private static func slots(_ prefixes: [String]) -> [Int] {
        Track.names.indices.prefix(52).filter { slot in prefixes.contains { Track.names[slot].hasPrefix($0) } }
    }
    static let jawMouthSlots = slots(["jaw", "mouth"])
    static let browSlots = slots(["brow"])
    static let eyeSlots = slots(["eye"])

    /// Include the actual end of the overlap just once, even between ticks.
    /// An offset can use real frames beyond the shorter track's original end.
    static func jawError(_ capture: Track, _ bake: Track, offset: Double) -> Double {
        let from = max(0, -offset)
        let to = min(Double(capture.durationMicroseconds)/1e6, Double(bake.durationMicroseconds)/1e6 - offset)
        guard offset.isFinite, from < to else { return .infinity }
        let first = Int((from*60 - 1e-10).rounded(.up)), last = Int((to*60 - 1e-10).rounded(.up))
        guard last >= first else { return .infinity }
        var sum = 0.0
        for index in first...last {
            let t = index == last ? to : capture.time(index)
            let a = index == last ? capture.sampled(at:t) : capture.frames[index]
            let (j,mix) = bake.interval(at:t+offset)
            // The 97-way search only needs the mouth. Don't allocate and
            // interpolate a complete face for every candidate and every tick.
            let left = bake.frames[j], right = bake.frames[j+1]
            let weight = Float(mix)
            for slot in jawMouthSlots {
                let value = weight == 1 ? right[slot] : left[slot] + (right[slot]-left[slot])*weight
                let d = Double(a[slot] - value)
                sum += d * d
            }
        }
        return (sum / Double((last - first + 1) * jawMouthSlots.count)).squareRoot()
    }

    static func compare(capture: Track, bake: Track) throws -> CaptureComparison {
        try Task.checkCancellation()
        var result = CaptureComparison()
        result.captureDuration = Double(capture.durationMicroseconds) / 1_000_000
        result.bakeDuration = Double(bake.durationMicroseconds) / 1_000_000
        let span = min(result.captureDuration, result.bakeDuration)
        guard span >= 0.5 else { throw StudioError("The capture and the bake share less than 0.5 s, too little to compare.") }
        result.compared = span
        let count = min(capture.frames.count,bake.frames.count)
        var sums = [0.0, 0.0, 0.0, 0.0, 0.0]
        for index in 0..<count {
            if index.isMultiple(of:256) { try Task.checkCancellation() }
            let t = index == count-1 ? span : Double(index) / 60
            let a = capture.sampled(at:t), b = bake.sampled(at:t)
            for (group, slots) in [jawMouthSlots, browSlots, eyeSlots, [52, 53, 54]].enumerated() {
                for slot in slots { let d = Double(a[slot] - b[slot]); sums[group] += d * d }
            }
            for eye in [55, 58] {
                let u = simd_normalize(SIMD3(Double(a[eye]), Double(a[eye+1]), Double(a[eye+2])))
                let v = simd_normalize(SIMD3(Double(b[eye]), Double(b[eye+1]), Double(b[eye+2])))
                // atan2 keeps its precision for the small angles that matter here.
                let angle = u == v ? 0 : atan2(simd_length(simd_cross(u, v)), simd_dot(u, v)) * 180 / .pi
                if angle.isFinite { sums[4] += angle * angle }
            }
        }
        let n = Double(count)
        result.jawMouth = (sums[0] / (n * Double(jawMouthSlots.count))).squareRoot()
        result.brows = (sums[1] / (n * Double(browSlots.count))).squareRoot()
        result.eyesLids = (sums[2] / (n * Double(eyeSlots.count))).squareRoot()
        result.head = (sums[3] / (n * 3)).squareRoot()
        result.gazeDegrees = (sums[4] / (n * 2)).squareRoot()
        // The nearest offset wins a tie, so a line that repeats itself is not moved by a whole period.
        let steps = Int((reach / step).rounded())
        var best = (error: result.jawMouth, offset: 0.0)
        for k in 1...steps {
            try Task.checkCancellation()
            for sign in [1.0, -1.0] {
                let offset = sign * Double(k) * step
                let error = jawError(capture, bake, offset: offset)
                if error < best.error - 1e-9 { best = (error, offset) }
            }
        }
        result.offset = best.offset
        result.jawMouthAtOffset = best.error
        return result
    }

    /// Compares an imported capture with the bake of a project's line.
    public static func compare(_ capture: ImportedCapture, with project: Project) throws -> CaptureComparison {
        try compare(capture: capture.track, bake: Track(Performer(project)))
    }

    /// `studio.bench` lines for one comparison, appended to `history`.
    static func record(_ result: CaptureComparison, seed: Int, machine: StudioBench.Machine, to history: URL) throws {
        guard history.isFileURL, history.pathExtension == "jsonl" else { throw StudioError("Choose a .jsonl history file.") }
        let fm = FileManager.default
        var data = Data()
        if fm.fileExists(atPath: history.path) {
            data = try Data(contentsOf: history)
            guard data.isEmpty || data.last == 10 else { throw StudioError("History ends with an incomplete record. Original file preserved.") }
            if !data.isEmpty { _ = try StudioBench.read(data) }
        } else {
            try fm.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.string(from: Date()), run = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (name, value, unit) in result.metrics {
            let record = StudioBench.Record(runID: run, format: "studio.bench", schemaVersion: 1, tool: Studio.cli, toolVersion: Studio.version,
                                            gitCommit: "unknown", dirty: true, date: date, machine: machine, gate: gate, metric: name,
                                            value: value, unit: unit, better: "lower", item: gate, threshold: nil, seed: seed, hash: nil)
            try record.validate()
            data.append(try encoder.encode(record))
            data.append(10)
        }
        try data.write(to: history, options: .atomic)
    }

    /// The Mac this runs on, described the way the bench describes it, without a stored installation identifier:
    /// a comparison measures a capture against a bake, not this machine.
    static func machine() -> StudioBench.Machine {
        func sysctl(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
            var bytes = [CChar](repeating: 0, count: size)
            guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
            return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        let info = ProcessInfo.processInfo
        return StudioBench.Machine(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), model: sysctl("hw.model"),
                                   chip: sysctl("machdep.cpu.brand_string"), memory: info.physicalMemory,
                                   os: info.operatingSystemVersionString, configuration: configuration)
    }

    public static let usage = """
      compare-capture <bundle.facecapture> (--speech <line.speech-info.json> | --track <track.facetrack|track.json>) [--emotion <name>] [--seed <number>] [--out <history.jsonl>]
    """

    public static func run(_ arguments: [String]) throws -> String {
        guard arguments.count >= 4, arguments.count.isMultiple(of: 2), arguments[0] == "compare-capture" else { throw StudioError("Usage:\n\(usage)") }
        var options = [String: String]()
        for index in stride(from: 2, to: arguments.count, by: 2) {
            guard ["--speech", "--track", "--emotion", "--seed", "--out"].contains(arguments[index]),
                  options.updateValue(arguments[index+1], forKey: arguments[index]) == nil else { throw StudioError("Usage:\n\(usage)") }
        }
        guard (options["--speech"] == nil) != (options["--track"] == nil) else { throw StudioError("Give either --speech or --track.\n\(usage)") }
        let capture = try CaptureImport.read(URL(fileURLWithPath: arguments[1]))
        let bake: Track
        if let path = options["--track"] {
            guard options["--emotion"] == nil, options["--seed"] == nil else { throw StudioError("--emotion and --seed apply to --speech.") }
            let url = URL(fileURLWithPath: path), data = try Data(contentsOf: url)
            bake = try url.pathExtension == "json" ? JSONDecoder().decode(Track.self, from: data) : Track(data)
            _ = try bake.encoded()
        } else {
            var project = Project()
            var line = try JSONDecoder().decode(Speech.self, from: Data(contentsOf: URL(fileURLWithPath: options["--speech"] ?? "")))
            try line.validate()
            // The capture's own audio drives the bake's prosody when the two are the same length.
            if let speech = capture.speech, let prosody = try? Prosody.read(speech, duration: line.duration) { line.prosody = prosody }
            let emotion = options["--emotion"] ?? line.emotion ?? capture.track.emotion
            guard let index = Engine.emotions.firstIndex(of: emotion) else { throw StudioError("Unknown emotion \(emotion).") }
            project["emotion"] = Double(index)
            if let text = options["--seed"] {
                guard let seed = UInt16(text) else { throw StudioError("The seed must be 0–65,535.") }
                project["seed"] = Double(seed)
            }
            project.input = try JSONEncoder().encode(line)
            bake = try Track(Performer(project))
        }
        let result = try compare(capture: capture.track, bake: bake)
        var lines = result.lines
        if let path = options["--out"] {
            let history = URL(fileURLWithPath: path)
            try record(result, seed: Int(bake.seed), machine: machine(), to: history)
            lines.append("\(result.metrics.count) records · gate \(gate) · \(history.lastPathComponent)")
        }
        return lines.joined(separator: "\n")
    }
}
