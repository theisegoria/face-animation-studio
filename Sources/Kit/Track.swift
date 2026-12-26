import Foundation
import FaceRuntime
import simd
import Darwin

/// The editor, capture viewer and FTRK share a 60 Hz grid with one exact
/// terminal key, which can follow the preceding frame by less than a microsecond.
public struct FaceFrameClock: Sendable {
    let durationMicroseconds: Int
    public var duration: Double { Double(durationMicroseconds) / 1_000_000 }
    private var last: Int { (durationMicroseconds * 60 + 999_999) / 1_000_000 }

    func seconds(at index: Int) -> Double {
        index >= last ? duration : Double(max(0,index)) / 60
    }

    public func nearestFrame(to seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        guard seconds < duration else { return last }
        let lower = min(last-1,Int(seconds*60))
        return seconds-self.seconds(at:lower) < self.seconds(at:lower+1)-seconds ? lower : lower+1
    }

    /// Recover a stepped key exactly without moving an arbitrary scrub across
    /// a half-open speech boundary. For example, 0.25 / 1.58 * 1.58 is < 0.25.
    func playhead(_ progress: Double) -> Double {
        let position = progress.isFinite ? min(1,max(0,progress)) : 0
        let t = position * duration
        let key = seconds(at:nearestFrame(to:t))
        return position == key / duration ? key : t
    }

    /// Evaluate only the bracketing keys. A rig can fit each key before
    /// interpolation, matching its exported glTF LINEAR sampler.
    func sample(at seconds: Double, frame: (Int) -> [Float]) -> [Float] {
        let t = min(duration,max(0,seconds))
        let tick = t * 60
        let nearest = tick.rounded()
        if abs(tick-nearest) < 1e-9 { return frame(Int(nearest)) }
        if t == duration { return frame(last) }
        let index = Int(tick)
        let start = self.seconds(at:index), end = self.seconds(at:index+1)
        return Track.interpolate(frame(index),frame(index+1),fraction:Float((t-start)/(end-start)))
    }

    /// Seek to the first real key in the requested direction after a scrub.
    /// Snap roundoff from converting a key to normalized slider progress and back.
    public func step(from progress: Double, forward: Bool) -> Double {
        let position = progress.isFinite ? min(1,max(0,progress)) : 0
        let tick = position * duration * 60
        let index = forward ? Int((tick + 1e-10).rounded(.down)) + 1
                            : Int((tick - 1e-10).rounded(.up)) - 1
        return seconds(at:index) / duration
    }
}

struct Track: Codable {
    let schemaVersion: Int
    let emotionArc: [EmotionSegment]?
    let gazeTargets: Bool?
    let reactionKinds: [ReactionKind]?
    let framesPerSecond: Int
    let durationMicroseconds: Int
    let emotion: String
    let seed: UInt32
    let channels: [String]
    let frames: [[Float]]

    static let names: [String] = Shape.allCases.map { String(describing: $0) } +
        ["headX", "headY", "headZ", "leftEyeX", "leftEyeY", "leftEyeZ", "rightEyeX", "rightEyeY", "rightEyeZ"]

    init(_ driver: Performer) {
        gazeTargets = driver.project.gazeTargets?.contains(where: { !$0.targets.isEmpty }) == true ? true : nil
        reactionKinds = driver.reactions.kinds.isEmpty ? nil : driver.reactions.kinds
        emotionArc = driver.emotionArc
        schemaVersion = emotionArc != nil ? 3 : (gazeTargets == true || reactionKinds != nil ? 2 : 1)
        framesPerSecond = 60
        durationMicroseconds = driver.microseconds
        emotion = Engine.emotions[driver.emotion]
        seed = driver.seed
        channels = Self.names
        frames = (0..<driver.count).map { frame in
            driver.pose(at: min(Double(frame)/60, Double(driver.microseconds)/1_000_000)).values
        }
    }

    func time(_ i: Int) -> Double { min(Double(i)/60, Double(durationMicroseconds)/1_000_000) }

    /// The final key can be a fraction of a 60 Hz interval after its predecessor.
    /// Snap exact keys that picked up rounding error in the playhead or offset.
    func interval(at seconds: Double) -> (index: Int, mix: Double) {
        let last = frames.count - 1
        guard seconds > 0 else { return (0,0) }
        guard seconds < time(last) else { return (last-1,1) }
        let index = min(last-1,Int(seconds*60))
        let start = time(index)
        let mix = (seconds-start)/(time(index+1)-start)
        if mix < 1e-10 { return (index,0) }
        if mix > 1-1e-10 { return (index,1) }
        return (index,mix)
    }

    /// Match face_eval, including the unit-length gaze directions between keys.
    func sampled(at seconds: Double) -> [Float] {
        let (i,fraction) = interval(at:seconds)
        return Self.interpolate(frames[i],frames[i+1],fraction:Float(fraction))
    }

    static func interpolate(_ left: [Float], _ right: [Float], fraction: Float) -> [Float] {
        var row = fraction == 1 ? right : left
        if fraction > 0 && fraction < 1 {
            for j in row.indices { row[j] += (right[j]-row[j])*fraction }
        }
        for j in [55,58] {
            let length = simd_length(SIMD3(row[j],row[j+1],row[j+2]))
            if length > 0 {
                row[j] /= length
                row[j+1] /= length
                row[j+2] /= length
            }
        }
        return row
    }

    func encoded() throws -> Data {
        let bits = reactionKinds?.reduce(UInt32(0)) { $0 | $1.bit } ?? 0
        let ordered = ReactionKind.allCases.filter { bits & $0.bit != 0 }
        if let emotionArc { try EmotionSegment.validate(emotionArc,duration:durationMicroseconds) }
        guard gazeTargets != false, reactionKinds == (ordered.isEmpty ? nil : ordered),
              schemaVersion == (emotionArc != nil ? 3 : (gazeTargets == true || bits != 0 ? 2 : 1)),
              framesPerSecond == 60, (1...600_000_000).contains(durationMicroseconds),
              frames.count == 1 + (durationMicroseconds * 60 + 999_999) / 1_000_000,
              channels == Self.names, let index = Engine.emotions.firstIndex(of: emotion),
              frames.allSatisfy({ $0.count == 61 }) else { throw StudioError("Invalid face track layout.") }
        var data = Data("FTRK".utf8)
        data.reserveCapacity(32 + frames.count * 244)
        let count = UInt32(emotionArc?.count ?? 0)
        var header: [UInt32] = [UInt32(schemaVersion) | (61 << 16), 60, UInt32(frames.count),
                                UInt32(durationMicroseconds), schemaVersion >= 2 ? 12 + 16*count : 0, seed, UInt32(index)]
        if schemaVersion >= 2 { header += [gazeTargets == true ? 1 : 0,bits,count] }
        for arc in emotionArc ?? [] {
            header += [UInt32((arc.start*1e6).rounded()),UInt32((arc.end*1e6).rounded()),
                       arc.multiplier.bitPattern,arc.source.code]
        }
        for word in header { withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) } }
        for row in frames { row.withUnsafeBytes { data.append(contentsOf: $0) } }
        try Self.validate(data)
        return data
    }

    private static func validate(_ data: Data) throws {
        var track = face_track()
        let valid = data.withUnsafeBytes { face_open(&track, $0.baseAddress, $0.count) != 0 }
        guard valid else { throw StudioError("Invalid FTRK header, size, channel bounds or gaze vector.") }
    }

    init(_ data: Data) throws {
        try Self.validate(data)
        func word(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        schemaVersion = Int(word(4) & 0xffff)
        gazeTargets = schemaVersion >= 2 && word(32) == 1 ? true : nil
        let bits = schemaVersion >= 2 ? word(36) : 0
        reactionKinds = bits == 0 ? nil : ReactionKind.allCases.filter { $0.bit & bits != 0 }
        if schemaVersion == 3 {
            emotionArc = (0..<Int(word(40))).map { i in
                let o = 44+16*i
                return EmotionSegment(start:Double(word(o))/1e6,end:Double(word(o+4))/1e6,
                                      multiplier:Float(bitPattern:word(o+8)),
                                      source:EmotionSegment.Source.allCases[Int(word(o+12))])
            }
        } else { emotionArc = nil }
        let start = 32 + Int(word(20))
        framesPerSecond = 60
        durationMicroseconds = Int(word(16))
        emotion = Engine.emotions[Int(word(28))]
        seed = word(24)
        channels = Self.names
        frames = data.withUnsafeBytes { bytes in
            let n = (bytes.count - start)/244
            return (0..<n).map { i in
                (0..<61).map { j in
                    let bits = bytes.loadUnaligned(fromByteOffset: start + i*244 + j*4, as: UInt32.self)
                    return Float(bitPattern: UInt32(littleEndian: bits))
                }
            }
        }
    }

    func write(_ url: URL, options: Data.WritingOptions = .atomic) throws {
        try fileData(for: url).write(to: url, options: options)
    }

    fileprivate func fileData(for url: URL) throws -> Data {
        let output: Data
        switch url.pathExtension.lowercased() {
        case "facetrack": output = try encoded()
        case "json":
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys]
            output = try e.encode(self)
        case "csv":
            var csv = "seconds," + channels.joined(separator: ",") + "\n"
            for (i, row) in frames.enumerated() {
                csv += "\(time(i))," + row.map { String($0) }.joined(separator: ",") + "\n"
            }
            output = Data(csv.utf8)
        case "gltf": output = try gltf()
        case "glb": output = try gltf(binary:true)
        default: throw StudioError("Choose .facetrack, .json, .csv, .gltf or .glb.")
        }
        return output
    }
}

/// Rigs, gaze and speech files can all have valid animation export extensions.
/// Keep the chosen output separate from the project's links, including redo.
private struct ProjectExport {
    private struct Revision: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds, nanoseconds: Int

        init?(_ url: URL) throws {
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
            guard !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix(".facecapture") }) else {
                throw StudioError("Choose an output outside the capture bundle.")
            }
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw StudioError("Could not check the export destination.")
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw StudioError("Choose a separate file instead of a folder or linked file.")
            }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    let url: URL
    private let original: Revision?

    init(_ url: URL) throws {
        self.url = url
        original = try Revision(url)
    }

    /// Read only the public serialized reference lists. Restoring the payload
    /// for every undo step would repeatedly decode embedded speech recordings.
    private func protect(_ histories: [HistoryTimeline], source: URL) throws {
        struct Links: Decodable { let references: [HistoryReference] }
        struct Change: Decodable { let before, after: Links }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var paths = Set<String>()
        for history in histories {
            guard history.warnings.isEmpty else {
                throw StudioError(String(localized: "Recover the project history before exporting."))
            }
            paths.formUnion(history.references.map(\.path))
            for step in history.steps {
                try Task.checkCancellation()
                let change = try decoder.decode(Change.self, from: encoder.encode(step))
                paths.formUnion(change.before.references.map(\.path))
                paths.formUnion(change.after.references.map(\.path))
            }
        }
        // Include enclosing folders because a linked folder pins its manifest.
        var targets: [stat] = []
        // A new file has no inode. Resolve its existing parent first so that
        // a folder alias cannot hide a linked directory higher in the path.
        var current = (original == nil ? url.deletingLastPathComponent() : url).resolvingSymlinksInPath()
        while true {
            var item = stat()
            guard stat(current.path, &item) == 0 else { throw StudioError("Could not check the export path.") }
            targets.append(item)
            if paths.isEmpty || current.pathComponents.count <= 1 { break }
            current.deleteLastPathComponent()
        }
        func check(_ input: URL) throws {
            var info = stat()
            if stat(input.path, &info) == 0 {
                if targets.contains(where: { $0.st_dev == info.st_dev && $0.st_ino == info.st_ino }) {
                    throw StudioError(String(localized: "Choose a separate file outside the project's linked folders."))
                }
            } else if original == nil, let parent = targets.first,
                      input.lastPathComponent.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame,
                      stat(input.deletingLastPathComponent().path, &info) == 0,
                      parent.st_dev == info.st_dev, parent.st_ino == info.st_ino {
                // A missing asset still owns its name, including after Save As.
                throw StudioError(String(localized: "A linked file is missing at this location. Choose another name or folder."))
            }
        }
        try check(source)
        for root in Set([source.deletingLastPathComponent(), source.resolvingSymlinksInPath().deletingLastPathComponent()]) {
            for path in paths { try check(root.appendingPathComponent(path)) }
        }
    }

    func publish(_ bytes: Data, source: URL?, histories: [HistoryTimeline?]) throws {
        if let source {
            var snapshots = histories.compactMap { $0 }
            do {
                snapshots.append(try HistoryTimeline(data: Data(contentsOf: source), tool: Studio.cli))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile && original == nil && !snapshots.isEmpty {
                // The first save can still be pending. Check the live links
                // and allow only a new file with exclusive creation.
            }
            try protect(snapshots, source: source)
        }
        try Task.checkCancellation()
        guard try Revision(url) == original else {
            throw StudioError("The output changed during export. Choose the destination again.")
        }
        try bytes.write(to: url, options: original == nil ? .withoutOverwriting : .atomic)
    }
}

extension Engine {
    public static func exportProject(at source: URL, to url: URL) throws {
        let destination = try ProjectExport(url)
        let history = try HistoryTimeline(data: Data(contentsOf: source), tool: Studio.cli)
        let data = try Track(Performer(Project.read(history.current))).fileData(for: url)
        try destination.publish(data, source: source, histories: [history])
    }

    @concurrent public static func exportEditor(_ project: Project, as format: String, to url: URL,
        document: @MainActor @Sendable () -> (URL?, HistoryTimeline?)) async throws {
        guard url.pathExtension.lowercased() == format else { throw StudioError("Choose a .\(format) filename.") }
        let (source, initial) = await document()
        let destination = try ProjectExport(url)
        let data = try Track(Performer(project)).fileData(for: url)
        let (current, latest) = await document()
        guard source == current else { throw StudioError("The project moved during export. Choose the destination again.") }
        try destination.publish(data, source: source, histories: [initial, latest])
    }

    public static func export(_ project: Project, to url: URL) throws {
        try export(project, as: url.pathExtension.lowercased(), to: url)
    }

    public static func export(_ project: Project, as format: String, to url: URL) throws {
        guard url.pathExtension.lowercased() == format else { throw StudioError("Choose a .\(format) filename.") }
        try Track(Performer(project)).write(url)
    }

    public static func attachingSpeech(_ data: Data?, named name: String?, to project: Project) throws -> Project {
        var next = project
        next.speechData = data
        next.speechName = name
        next.features = nil
        if let data {
            let driver = try Performer(next)
            next.features = try Prosody.read(data, duration: driver.speech.duration)
        }
        return next
    }

    public static func run(_ args: [String]) throws -> String {
        if let verb = args.first, ["gaze-edit","gaze-export","gaze-review"].contains(verb) { return try GazeCommand.run(args) }
        if args.first == "style-edit" { return try FaceStyleHistory.run(Array(args.dropFirst())) }
        guard args.count >= 2 else { throw StudioError(help) }
        if args[0] == "stream" || args[0] == "stream-profile" { return try streamCommand(args) }
        if args[0] == "kana" { return try KanaTiming.command(args) }
        let source = URL(fileURLWithPath: args[1])
        if args[0] == "rig-info",args.count == 2 {
            return try FaceRig(contentsOf:source).inspection()
        }
        if args[0] == "contact-profile" {
            guard args.count == 4, args[2] == "--out" else { throw StudioError(help) }
            let output = URL(fileURLWithPath:args[3])
            try FaceRig(contentsOf:source).exportContactProfile(to:output)
            return "Wrote \(output.lastPathComponent) for the bundled S-11 rig."
        }
        let data = try Data(contentsOf: source)
        if args[0] == "inspect", args.count == 2 {
            let track = try Track(data)
            let gaze = track.gazeTargets == true ? " · gazeTargets" : ""
            let reactions = track.reactionKinds.map { " · " + $0.map(\.rawValue).joined(separator: ", ") } ?? ""
            let arcs = track.emotionArc.map { records in
                " · emotionArc " + records.map { $0.source.rawValue + " " + String(format:"%.3f", $0.multiplier) }.joined(separator:", ")
            } ?? ""
            return "FTRK v\(track.schemaVersion) · \(track.frames.count) frames at 60 Hz · \(track.durationMicroseconds) µs · 52 shapes · \(track.emotion) · seed \(track.seed)\(gaze)\(reactions)\(arcs)"
        }
        guard args.count >= 4, args.count.isMultiple(of: 2), args[args.count-2] == "--out" else {
            throw StudioError(help)
        }
        let output = URL(fileURLWithPath: args[args.count-1])
        let track: Track
        var rig: FaceRig?
        var lips: String?, blinks: String?
        switch args[0] {
        case "bake":
            var line = try JSONDecoder().decode(Speech.self, from: data)
            try line.validate()
            var p = try performanceDefaults(args, end: args.count-2, emotion: line.emotion)
            var arcLanguage: String?
            for i in stride(from: 2, to: args.count-2, by: 2) {
                let value = args[i+1]
                switch args[i] {
                case "--rig" where rig == nil:
                    rig = try FaceRig(contentsOf:URL(fileURLWithPath:value))
                case "--lip-contact": lips = value
                case "--blink-contact": blinks = value
                case "--arc-text":
                    let text = try String(contentsOf:URL(fileURLWithPath:value),encoding:.utf8)
                    p.emotionText = EmotionText(text)
                case "--arc-language":
                    guard ["en","ja"].contains(value) else { throw StudioError(help) }
                    arcLanguage = value
                case "--reactions":
                    p.reactionCues = try ReactionCue.read(Data(contentsOf: URL(fileURLWithPath: value)))
                case "--targets":
                    p.gazeTargets = try GazeSnapshot.read(Data(contentsOf: URL(fileURLWithPath: value)))
                case "--style","--seed","--emotion": continue
                case "--audio":
                    let pcm = try Data(contentsOf: URL(fileURLWithPath: value))
                    line.prosody = try Prosody.read(pcm, duration: line.duration)
                default: throw StudioError(help)
                }
            }
            if let arcLanguage {
                guard p.emotionText != nil else { throw StudioError("--arc-language requires --arc-text.") }
                p.language = arcLanguage
            }
            p.input = try JSONEncoder().encode(line)
            track = try Track(Performer(p))
        case "convert":
            for i in stride(from:2,to:args.count-2,by:2) {
                switch args[i] {
                case "--rig" where rig == nil: rig = try FaceRig(contentsOf:URL(fileURLWithPath:args[i+1]))
                case "--lip-contact" where lips == nil: lips = args[i+1]
                case "--blink-contact" where blinks == nil: blinks = args[i+1]
                default: throw StudioError(help)
                }
            }
            if source.pathExtension.lowercased() == "json" {
                track = try JSONDecoder().decode(Track.self, from: data)
                _ = try track.encoded()
            } else { track = try Track(data) }
        default: throw StudioError(help)
        }
        let fit = try S11Fit.requested(lips:lips,blinks:blinks,rig:rig)
        if let rig { try rig.export(track,to:output,fit:fit) }
        else { try track.write(output) }
        var result = "Wrote \(track.frames.count) frames to \(output.lastPathComponent)."
        if fit.lips { result += " Fitted S-11 lip contact." }
        if fit.blinks { result += " Fitted S-11 blinks." }
        return result
    }
}
