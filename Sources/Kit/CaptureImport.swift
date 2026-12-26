import Foundation
import Darwin
import simd
import CompanionFormat

/// What an import did to a capture, for the command output and the app.
public struct CaptureImportReport: Sendable, Equatable {
    public struct Gap: Sendable, Equatable {
        /// Seconds from the first frame.
        public let start, end: Double
    }
    public var captureId = ""
    public var prompt = ""
    public var language = ""
    public var emotion = "neutral"
    public var emotionFromCapture = false
    public var device = ""
    public var capabilities = [String]()
    public var capturedFrames = 0
    public var untrackedFrames = 0
    public var droppedFrames = 0
    public var captureRate = 0.0
    public var outputFrames = 0
    public var durationSeconds = 0.0
    /// Stretches longer than 100 ms without a tracked frame. The last tracked value is held across each.
    public var gaps = [Gap]()
    /// Output samples whose gaze pointed backward and was moved to the nearest valid direction.
    public var gazeClamps = 0
    /// Output samples with a coefficient outside 0 to 1 that was clamped.
    public var coefficientClamps = 0
    public var neutralFrames = 0
    var sampling: [CaptureSampling] = []
    public var hasAudio = false
    public var words = 0

    public var lines: [String] {
        var lines = [
            "Capture \(captureId)",
            "Prompt (\(language)): \(prompt)",
            "Device: \(device)" + (capabilities.isEmpty ? " · no depth sensor reported" : " · " + capabilities.joined(separator: ", ")),
            String(format: "Captured: %d frames at %.2f Hz, %d untracked, %d dropped on the phone",
                   capturedFrames, captureRate, untrackedFrames, droppedFrames),
            String(format: "Track: %d frames at 60 Hz, %.3f s", outputFrames, durationSeconds),
            "Head: relative to the mean of \(neutralFrames) tracked frames in the neutral window",
            "Gaps held: \(gaps.count)" + (gaps.isEmpty ? "" : " (" + gaps.map { String(format: "%.3f–%.3f s", $0.start, $0.end) }.joined(separator: ", ") + ")"),
            "Gaze clamps: \(gazeClamps)",
            "Coefficient clamps: \(coefficientClamps)",
            "Emotion: \(emotion)" + (emotionFromCapture ? " (from the capture's prompt)" : " (the capture has none, so the default)")
                + ". It labels the track and does not change a captured frame.",
            "Seed: 0. A capture has no random part, and the track format requires a seed.",
            "Audio: " + (hasAudio ? "speech24k.wav is in the capture" : "none") + (words > 0 ? " · \(words) timed words" : "")
        ]
        if neutralFrames == 0 { lines.insert("Warning: no tracked frame in the neutral window. The first tracked frame is the head reference.", at: 6) }
        return lines
    }
}

/// Turns a `.facecapture` from the iPhone into the studio's 61-channel track.
public enum CaptureImport {
    public static let typeIdentifier = FaceCapture.format
    public static let fileExtension = FaceCapture.fileExtension
    /// The longest stretch without a tracked frame that is still interpolated across.
    public static let gapSeconds = FaceTrackingClock.gapSeconds

    struct Sample {
        var time: Double
        var weights: [Float]
        var head: SIMD3<Float>
        var left, right: SIMD3<Float>
    }

    /// Angles for a rotation the studio builds as Z · Y · X (`Engine.orientation`).
    static func angles(_ r: simd_float3x3, near previous: SIMD3<Float>) -> SIMD3<Float> {
        let sinY = max(-1, min(1, -r[0][2]))
        var primary = SIMD3(atan2(r[1][2], r[2][2]), asin(sinY), atan2(r[0][1], r[0][0]))
        if abs(sinY) > 0.999 {
            // Near profile, asin loses the turn's small distance from ±90°.
            // At the pole only Z ∓ X is observable. Keep the previous X and
            // recover Z from the well-conditioned second column of Z · Y · X.
            let cosY = simd_length(SIMD2(r[0][0], r[0][1]))
            primary.y = atan2(sinY, cosY)
            if cosY < 1e-6 { primary.x = previous.x }
            let z = atan2(-r[1][0], r[1][1]) + atan2(sinY * sin(primary.x), cos(primary.x))
            primary.z = atan2(sin(z), cos(z))
        }
        // The two equivalent Euler triples can be almost π apart on both
        // X and Z. Follow the nearer one before linear resampling and FTRK
        // playback. Keep each component in the format's closed ±π range.
        func halfTurn(_ angle: Float, near prior: Float) -> Float {
            if angle == 0 { return prior < 0 ? -.pi : .pi }
            return angle < 0 ? angle + .pi : angle - .pi
        }
        let other = SIMD3(halfTurn(primary.x, near: previous.x),
                          halfTurn(-primary.y, near: previous.y),
                          halfTurn(primary.z, near: previous.z))
        return simd_distance_squared(other, previous) < simd_distance_squared(primary, previous) ? other : primary
    }

    static func rotation(_ m: simd_float4x4) -> simd_quatf {
        // Remove any scale before reading the rotation.
        let x = simd_normalize(SIMD3(m[0][0], m[0][1], m[0][2]))
        var y = SIMD3(m[1][0], m[1][1], m[1][2])
        y = simd_normalize(y - x * simd_dot(x, y))
        return simd_quatf(simd_float3x3(x, y, simd_cross(x, y)))
    }

    /// A unit vector with z > 0, and whether the input had to be moved to get there.
    static func forward(_ v: SIMD3<Float>) -> (SIMD3<Float>, Bool) {
        let length = simd_length(v)
        guard length.isFinite, length > 1e-6 else { return ([0, 0, 1], true) }
        var unit = v / length
        guard unit.z < 0.01 else { return (unit, false) }
        // The nearest direction that still faces forward keeps x and y and lifts z just above zero.
        let flat = SIMD2(unit.x, unit.y), size = simd_length(flat)
        guard size > 1e-6 else { return ([0, 0, 1], true) }
        let z: Float = 0.01
        let scaled = flat / size * (1 - z * z).squareRoot()
        unit = [scaled.x, scaled.y, z]
        return (unit, true)
    }

    static func convert(_ capture: FaceCapture) throws -> (track: Track, report: CaptureImportReport) {
        var report = CaptureImportReport()
        let frames = capture.frames
        let first = frames[0].timestamp, last = frames[frames.count-1].timestamp
        let clock = FaceTrackingClock(first: first, last: last)
        let span = clock.duration
        guard let microseconds = Int(exactly: (span * 1_000_000).rounded()), (1...600_000_000).contains(microseconds) else {
            throw StudioError(String(format: "The capture spans %.3f s. A face track holds more than 0 s and at most 600 s.", span))
        }
        let tracked = frames.filter(\.isTracked)
        guard !tracked.isEmpty else { throw StudioError("The capture has no tracked frame, so there is no face to import.") }
        let halfMicrosecond = FaceTrackingClock.halfMicrosecond
        let roundoff = clock.roundoff
        report.captureId = capture.captureId
        report.prompt = capture.studio.prompt.text
        report.language = capture.studio.prompt.language
        report.emotion = capture.studio.prompt.emotion ?? "neutral"
        report.emotionFromCapture = capture.studio.prompt.emotion != nil
        report.device = capture.manifest.device.model
        report.capabilities = capture.manifest.device.capabilities
        report.capturedFrames = frames.count
        report.untrackedFrames = frames.count - tracked.count
        report.droppedFrames = capture.studio.droppedFrames ?? 0
        report.captureRate = span > 0 ? Double(frames.count - 1) / span : 0
        report.hasAudio = capture.speech != nil
        report.words = capture.words?.count ?? 0

        // The head reference is the mean pose while the reader looked at the lens with a relaxed face.
        let window = capture.studio.neutral
        var neutral = tracked.filter {
            let time = $0.timestamp - first
            return time >= window.start - roundoff && time <= window.end + roundoff
        }
        report.neutralFrames = neutral.count
        if neutral.isEmpty { neutral = [tracked[0]] }
        let anchor = rotation(neutral[0].head)
        var sum = simd_float4(repeating: 0)
        for frame in neutral {
            var q = rotation(frame.head)
            if simd_dot(q.vector, anchor.vector) < 0 { q = simd_quatf(vector: -q.vector) }
            sum += q.vector
        }
        let rest = simd_quatf(vector: simd_normalize(sum)).inverse

        // A take may begin in profile before its neutral window.
        var previousHead = SIMD3<Float>.zero
        let samples = tracked.map { frame -> Sample in
            let relative = simd_float3x3(rest * rotation(frame.head))
            let head = angles(relative, near: previousHead)
            previousHead = head
            let left = frame.leftEye, right = frame.rightEye
            return Sample(time: frame.timestamp - first, weights: Array(frame.coefficients), head: head,
                          left: SIMD3(left[2][0], left[2][1], left[2][2]), right: SIMD3(right[2][0], right[2][1], right[2][2]))
        }
        clock.visitGaps(in: samples.lazy.map(\.time)) { start, end in
            report.gaps.append(.init(start: start, end: end))
        }

        let count = 1 + (microseconds * 60 + 999_999) / 1_000_000
        let duration = Double(microseconds) / 1_000_000
        var rows = [[Float]]()
        rows.reserveCapacity(count)
        var cursor = 0
        for index in 0..<count {
            let time = min(Double(index) / 60, duration)
            while cursor + 1 < samples.count, samples[cursor+1].time <= time { cursor += 1 }
            var a = samples[cursor]
            var b = a
            var mix: Float = 0
            if time >= a.time, cursor + 1 < samples.count {
                let next = samples[cursor + 1]
                if next.time - a.time <= clock.bridgeLimit {
                    // Preserve the original interpolant, including rounding on
                    // continuously tracked samples close to an output tick.
                    b = next
                    mix = Float((time - a.time) / (b.time - a.time))
                } else if next.time - time <= halfMicrosecond {
                    // A held stretch ends at the recovered pose, even when the
                    // rounded track endpoint is just short of its timestamp.
                    a = next
                    b = next
                }
            }
            let direct = min(abs(time - a.time), abs(time - b.time)) <= halfMicrosecond
            report.sampling.append(direct ? .source : (a.time == b.time ? .held : .interpolated))
            var row = [Float](repeating: 0, count: 61)
            var clamped = false
            for slot in 0..<52 {
                let value = a.weights[slot] + (b.weights[slot] - a.weights[slot]) * mix
                if value < 0 || value > 1 { clamped = true }
                row[slot] = min(1, max(0, value))
            }
            if clamped { report.coefficientClamps += 1 }
            let head = a.head + (b.head - a.head) * mix
            for axis in 0..<3 { row[52+axis] = max(-.pi, min(.pi, head[axis])) }
            var moved = false
            for (slot, pair) in [(55, (a.left, b.left)), (58, (a.right, b.right))] {
                let (gaze, changed) = forward(simd_normalize(pair.0) + (simd_normalize(pair.1) - simd_normalize(pair.0)) * mix)
                if changed { moved = true }
                row[slot] = gaze.x; row[slot+1] = gaze.y; row[slot+2] = gaze.z
            }
            if moved { report.gazeClamps += 1 }
            rows.append(row)
        }
        report.outputFrames = count
        report.durationSeconds = duration
        let track = Track(captured: rows, durationMicroseconds: microseconds, emotion: report.emotion)
        _ = try track.encoded()
        return (track, report)
    }

    /// Reads and validates a bundle, then converts it.
    public static func read(_ bundle: URL) throws -> ImportedCapture {
        let capture: FaceCapture
        do { capture = try FaceCapture.read(bundle) }
        catch let error as CaptureError { throw StudioError(error.message) }
        return try ImportedCapture(capture,sourceBundle:bundle)
    }

    /// Validates and converts a bundle whose files are already in memory, as a document window holds them.
    public static func read(manifest: Data, files: [String: Data]) throws -> ImportedCapture {
        let capture: FaceCapture
        do { capture = try FaceCapture.read(manifest: manifest, files: files) }
        catch let error as CaptureError { throw StudioError(error.message) }
        return try ImportedCapture(capture)
    }

    /// Converts a bundle and writes the track as `.facetrack`, `.json`, `.csv`, `.gltf` or `.glb`.
    @discardableResult public static func write(bundle: URL, to output: URL) throws -> CaptureImportReport {
        let imported = try read(bundle)
        try imported.write(to: output)
        return imported.report
    }

    /// Check the final destination as well as any temporary file used for linking.
    /// The actual writes are exclusive so a file created after this check also survives.
    static func checkDestination(_ output: URL, source: URL?) throws {
        let parent = output.deletingLastPathComponent().resolvingSymlinksInPath()
        let inSource = source.map { parent.pathComponents.starts(with:$0.resolvingSymlinksInPath().pathComponents) } ?? false
        guard output.isFileURL, !inSource,
              !parent.pathComponents.contains(where:{ $0.lowercased().hasSuffix("." + fileExtension) }),
              !FileManager.default.fileExists(atPath:output.path) else {
            throw StudioError(String(localized:"Choose a new output file outside the capture bundle."))
        }
        guard !CaptureSet.isTimingDestination(output) else {
            throw StudioError(String(localized:"This name is reserved for speech timing. Choose a name such as Take-track.json."))
        }
    }
}

/// A capture after conversion: the track, the report and what the preview needs.
public struct ImportedCapture: Sendable {
    public let report: CaptureImportReport
    public let coverage: CaptureCoverage
    public let duration: Double
    public let frameCount: Int
    public let speech: Data?
    public let words: [WordTiming]
    let track: Track
    let sourceBundle: URL?

    init(_ capture: FaceCapture, sourceBundle: URL? = nil) throws {
        self.sourceBundle = sourceBundle
        let result = try CaptureImport.convert(capture)
        track = result.track
        report = result.report
        coverage = CaptureCoverage(result.report.sampling)
        duration = Double(result.track.durationMicroseconds) / 1_000_000
        frameCount = result.track.frames.count
        speech = capture.speech
        words = capture.words ?? []
    }

    public func write(to url: URL) throws { try excerpt(fullRange).write(to:url) }

    /// Retarget the measured performance directly. No speech analysis, seeded
    /// gestures or capture metadata is added to the rig.
    public func write(rig: FaceRig, to url: URL, fitLips: Bool) throws {
        try write(rig:rig,to:url,fit:S11Fit(lips:fitLips))
    }

    public func write(rig: FaceRig, to url: URL, fit: S11Fit = .source) throws {
        try excerpt(fullRange).write(to:url,rig:rig,fit:fit)
    }

    public func preview(rig: FaceRig, time progress: Double, fitLips: Bool) throws -> Preview {
        try preview(rig:rig,time:progress,fit:S11Fit(lips:fitLips))
    }

    public func preview(rig: FaceRig, time progress: Double, fit: S11Fit = .source) throws -> Preview {
        let seconds = min(1,max(0,progress)) * duration
        let values = fit != .source || rig.supportsS11Contact
            ? try rig.contactCalibration().sample(seconds:seconds,duration:duration,fit:fit) { track.frames[$0] }
            : pose(at:seconds)
        let mesh = try rig.mesh(Pose(values:values))
        return Preview(mesh:mesh,metrics:[("Frames","\(frameCount)")],duration:duration)
    }

    /// The 61 channel values at `seconds`, interpolated the way the runtime does.
    public func pose(at seconds: Double) -> [Float] {
        track.sampled(at:seconds)
    }

    /// One channel on the shared time axis. A shorter bake clips the tail of
    /// the take instead of compressing the entire take into the shorter line.
    public func curve(_ channel: String, points: Int = 360, through seconds: Double? = nil) -> [Float] {
        guard let slot = Track.names.firstIndex(of: channel) else { return [] }
        let span = min(duration,seconds ?? duration)
        guard span.isFinite, span > 0 else { return [] }
        let count = max(2, min(points, track.frames.count))
        return (0..<count).map { pose(at: Double($0) * span / Double(count - 1))[slot] }
    }

    /// The existing 3D mask posed by the capture.
    public func preview(time progress: Double) -> Preview {
        var pose = Pose()
        pose.values = self.pose(at: min(1, max(0, progress)) * duration)
        let mask = Mask(pose)
        let turn = Engine.orientation(pose)
        var mesh = Mesh()
        for i in stride(from: 0, to: mask.points.count, by: 3) {
            mesh.triangle(turn.act(mask.points[i]), turn.act(mask.points[i+1]), turn.act(mask.points[i+2]), mask.colors[i])
        }
        return Preview(mesh: mesh, metrics: [("Frames", "\(frameCount)")], duration: duration)
    }
}

extension Track {
    /// A track from captured rows. It has no arc, gaze targets or reactions, so it is schema version 1.
    init(captured frames: [[Float]], durationMicroseconds: Int, emotion: String) {
        schemaVersion = 1
        emotionArc = nil
        gazeTargets = nil
        reactionKinds = nil
        framesPerSecond = 60
        self.durationMicroseconds = durationMicroseconds
        self.emotion = emotion
        seed = 0
        channels = Self.names
        self.frames = frames
    }
}

/// `import-capture` and `capture-dump` for the command-line tool.
public enum CaptureCommand {
    public static let usage = """
    import-capture <bundle.facecapture> --out <line.facetrack|line.json|line.csv|mask.gltf|mask.glb> [--project <file.\(Studio.projectExtension)>]
    import-capture <bundle.facecapture> --rig <rig.gltf|rig.glb> [--lip-contact source|fitted] [--blink-contact source|fitted] --out <animated.gltf|animated.glb> [--project <file.\(Studio.projectExtension)>]
      Both exports accept [--range FIRST:LAST|words:FIRST:LAST|longest] [--holds allow|reject].
      Frame and word indices are zero-based and inclusive. Project links always copy the complete recording.
    capture-ranges <bundle.facecapture> [--range FIRST:LAST|words:FIRST:LAST|longest]
    capture-dump <bundle.facecapture> [--frames N]
    \(CaptureCompare.usage.trimmingCharacters(in: .whitespacesAndNewlines))
    \(CaptureAlignment.usage.trimmingCharacters(in: .whitespacesAndNewlines))
    \(CaptureSet.usage.trimmingCharacters(in: .whitespacesAndNewlines))
    """

    public static let names: Set<String> = ["import-capture", "capture-ranges", "capture-dump", "compare-capture", "align-capture", "capture-set"]

    static func options(_ arguments: ArraySlice<String>, accepted: Set<String>) throws -> [String: String] {
        var values = [String: String]()
        var rest = arguments
        while let key = rest.popFirst() {
            guard accepted.contains(key), values[key] == nil, let value = rest.popFirst(), !value.isEmpty else {
                throw StudioError(usage)
            }
            values[key] = value
        }
        return values
    }

    /// Claim the file before the project can acquire a link. The writer and
    /// linker are separate so no capture copy or history edit runs on a lost race.
    static func publishLinkedExport(to output: URL, write: (URL) throws -> Void,
                                    attach: () throws -> HistoryReference) throws -> HistoryReference {
        let staging = output.deletingLastPathComponent().appendingPathComponent(".face-import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let prepared = staging.appendingPathComponent(output.lastPathComponent)
        // Never recursively delete a directory that might hold a raced-in file.
        var published = false
        defer {
            if !published { unlink(prepared.path) }
            rmdir(staging.path)
        }
        try write(prepared)

        // Pin the inode until rollback finishes so another file cannot reuse its ID.
        let handle = try FileHandle(forReadingFrom: prepared)
        defer { try? handle.close() }
        var original = stat()
        guard fstat(handle.fileDescriptor, &original) == 0 else { throw StudioError("Could not inspect the prepared export.") }
        let digest = try CaptureBundle.sha256(file: prepared).sha256
        let exclusive = UInt32(RENAME_EXCL)
        guard renamex_np(prepared.path, output.path, exclusive) == 0 else {
            throw StudioError("Could not publish the export. Choose a new file in a writable folder.")
        }
        published = true
        do { return try attach() }
        catch {
            func unchanged(_ url: URL) -> Bool {
                var item = stat()
                return lstat(url.path, &item) == 0 && item.st_dev == original.st_dev && item.st_ino == original.st_ino
                    && item.st_nlink == 1 && item.st_size == original.st_size
                    && item.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec
                    && item.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
            }
            guard unchanged(output) else { throw error }
            // A replacement can arrive even between the identity check and the
            // rename. Recheck the private copy before deleting anything.
            let rollback = staging.appendingPathComponent(UUID().uuidString)
            guard renamex_np(output.path, rollback.path, exclusive) == 0 else {
                throw StudioError("\(error.localizedDescription) Check the export at \(output.path).")
            }
            if unchanged(rollback), (try? CaptureBundle.sha256(file: rollback).sha256) == digest {
                guard unlink(rollback.path) == 0 else {
                    throw StudioError("\(error.localizedDescription) The staged export remains at \(rollback.path).")
                }
            } else if renamex_np(rollback.path, output.path, exclusive) != 0 {
                throw StudioError("\(error.localizedDescription) A changed file was preserved at \(rollback.path).")
            }
            throw error
        }
    }

    public static func run(_ arguments: [String]) throws -> String {
        if arguments.first == "compare-capture" { return try CaptureCompare.run(arguments) }
        if arguments.first == "align-capture" { return try CaptureAlignment.run(arguments) }
        if arguments.first == "capture-set" { return try CaptureSet.run(arguments) }
        guard arguments.count >= 2 else { throw StudioError(usage) }
        let bundle = URL(fileURLWithPath: arguments[1]).absoluteURL.standardizedFileURL
        switch arguments[0] {
        case "capture-ranges":
            let values = try options(arguments.dropFirst(2),accepted:["--range"])
            return try ranges(CaptureImport.read(bundle),spec:values["--range"])
        case "import-capture":
            let values = try options(arguments.dropFirst(2), accepted: ["--out", "--project", "--rig", "--range", "--holds", "--lip-contact", "--blink-contact"])
            guard ["allow","reject"].contains(values["--holds"] ?? "allow") else { throw StudioError(usage) }
            guard let out = values["--out"] else { throw StudioError(usage) }
            let output = URL(fileURLWithPath: out).absoluteURL.standardizedFileURL
            let ext = output.pathExtension.lowercased()
            guard ["facetrack","json","csv","gltf","glb"].contains(ext) else {
                throw StudioError("Choose .facetrack, .json, .csv, .gltf or .glb.")
            }
            try CaptureImport.checkDestination(output,source:bundle)
            guard values["--rig"] == nil || ext == "gltf" || ext == "glb" else { throw StudioError(usage) }
            let rig = try values["--rig"].map { try FaceRig(contentsOf:URL(fileURLWithPath:$0)) }
            let fit = try S11Fit.requested(lips:values["--lip-contact"],blinks:values["--blink-contact"],rig:rig)
            let imported = try CaptureImport.read(bundle)
            let clip = try imported.excerpt(range(values["--range"],in:imported),rejectHolds:values["--holds"] == "reject")
            var lines = imported.report.lines
            if values["--range"] != nil || values["--holds"] != nil {
                let r = clip.report
                lines.append("Selection \(r.first)…\(r.last) · \(r.directSamples) direct · \(r.interpolatedSamples) interpolated · \(r.heldSamples) held")
                if values["--project"] != nil { lines.append("Project reference includes the complete source capture.") }
            }
            if let project = values["--project"] {
                let reference = try publishLinkedExport(to: output) { prepared in
                    try clip.write(to: prepared, rig: rig, fit: fit)
                } attach: {
                    try CaptureLink.attach(bundle: bundle, toProject: URL(fileURLWithPath: project).absoluteURL.standardizedFileURL)
                }
                lines.append("Linked in \(URL(fileURLWithPath: project).lastPathComponent) as \(reference.role): \(reference.path)")
            } else { try clip.write(to: output, rig: rig, fit: fit) }
            if let path = values["--rig"] {
                lines.append("Mapped 52 channels and head rotation to \(URL(fileURLWithPath:path).lastPathComponent).")
                if fit.lips { lines.append("Fitted S-11 lip contact.") }
                if fit.blinks { lines.append("Fitted S-11 blinks.") }
            }
            lines.append("Wrote \(clip.report.frameCount) frames to \(output.lastPathComponent).")
            return lines.joined(separator: "\n")
        case "capture-dump":
            let values = try options(arguments.dropFirst(2), accepted: ["--frames"])
            let limit = try values["--frames"].map { text -> Int in
                guard let n = Int(text), n >= 0 else { throw StudioError(usage) }
                return n
            } ?? 5
            return try dump(bundle, frames: limit)
        default: throw StudioError(usage)
        }
    }

    /// Prints the manifest and the first frames of `frames.bin` as text.
    static func dump(_ bundle: URL, frames limit: Int) throws -> String {
        let capture: FaceCapture
        do { capture = try FaceCapture.read(bundle) }
        catch let error as CaptureError { throw StudioError(error.message) }
        let studio = capture.studio
        var lines = [
            "\(FaceCapture.format) v\(capture.manifest.formatVersion) · \(capture.captureId) · \(capture.manifest.createdAt)",
            "app \(capture.manifest.app.name) \(capture.manifest.app.version) (\(capture.manifest.app.build)) · device \(capture.manifest.device.model) · iOS \(capture.manifest.device.systemVersion)",
            "clock \(capture.manifest.clock.source) in \(capture.manifest.clock.unit)" + (capture.manifest.clock.audio.map { " · audio \($0)" } ?? ""),
            "prompt [\(studio.prompt.language)] \(studio.prompt.text)",
            String(format: "frames %d · %.6f s · video %d fps %dx%d · neutral %.2f–%.2f s", studio.frameCount,
                   studio.durationSeconds, studio.videoFormat.fps, studio.videoFormat.width, studio.videoFormat.height,
                   studio.neutral.start, studio.neutral.end)
        ]
        for file in capture.manifest.files { lines.append("file \(file.path) · \(file.role) · \(file.bytes) bytes · \(file.sha256)") }
        lines.append("frames.bin: FCAP v\(FaceFrameFile.version) · \(capture.frames.count) frames · \(FaceFrame.floatCount) floats per frame")
        let first = capture.frames[0].timestamp
        func list(_ values: some Sequence<Float>) -> String { values.map { String(format: "%.4f", $0) }.joined(separator: " ") }
        for (index, frame) in capture.frames.prefix(limit).enumerated() {
            lines.append(String(format: "frame %d  t=%.6f (+%.6f)  tracked=%d camera=%d", index, frame.timestamp,
                                frame.timestamp - first, frame.isTracked ? 1 : 0, frame.isCameraNormal ? 1 : 0))
            lines.append("  coefficients " + list(frame.coefficients))
            lines.append("  head " + list(frame.values[52..<68]))
            lines.append("  leftEye " + list(frame.values[68..<84]))
            lines.append("  rightEye " + list(frame.values[84..<100]))
            lines.append("  lookAt " + list(frame.values[100..<103]))
        }
        if capture.frames.count > limit { lines.append("… \(capture.frames.count - limit) more frames (use --frames N)") }
        return lines.joined(separator: "\n")
    }
}

/// Copies a capture beside a project and records it in the project's `suite.references`.
public enum CaptureLink {
    public static let kind = "capture"
    public static let folder = "captures"

    static func validate(_ bytes: Data, _ ext: String) throws {
        if ext == "facestyle" { _ = try FaceStyle.read(bytes) }
        else { _ = try Project.read(bytes) }
    }

    /// Preferred short role. If it is already in use, try the complete capture ID.
    public static func role(captureId: String) -> String {
        "capture-" + captureId.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(12)
    }

    @discardableResult
    public static func attach(bundle: URL, toProject project: URL) throws -> HistoryReference {
        let manager = FileManager.default
        let manifest: CaptureManifest
        let source: Data
        do {
            source = try CaptureBundle.manifestData(at: bundle)
            manifest = try CaptureBundle.manifest(source, format: FaceCapture.format, maximumVersion: FaceCapture.formatVersion)
            try CaptureBundle.verifyFiles(of: manifest, at: bundle)
        } catch let error as CaptureError { throw StudioError(error.message) }
        guard manager.fileExists(atPath: project.path) else { throw StudioError("Cannot find the project to link the capture to.") }
        let folder = project.deletingLastPathComponent().appendingPathComponent(Self.folder, isDirectory: true)
        let destination = folder.appendingPathComponent(bundle.lastPathComponent)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw StudioError("The project's captures folder cannot be a symbolic link.")
        }
        var copied = false
        if manager.fileExists(atPath: destination.path) {
            guard (try? CaptureBundle.manifestData(at: destination)) == source else {
                throw StudioError("A different capture named \(bundle.lastPathComponent) is already in the project's captures folder.")
            }
            do { try CaptureBundle.verifyFiles(of: manifest, at: destination) }
            catch let error as CaptureError { throw StudioError("The project's copy is damaged. \(error.message)") }
        } else {
            // Copy to a scratch name first, so a failed copy never leaves half a bundle under the real name.
            let scratch = folder.appendingPathComponent("incoming-" + UUID().uuidString)
            do {
                try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
                for file in manifest.files {
                    let target = scratch.appendingPathComponent(file.path)
                    try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try manager.copyItem(at: bundle.appendingPathComponent(file.path), to: target)
                }
                try source.write(to: scratch.appendingPathComponent(CaptureBundle.manifestName))
                try CaptureBundle.verifyFiles(of: manifest, at: scratch)
                try manager.moveItem(at: scratch, to: destination)
            } catch {
                try? manager.removeItem(at: scratch)
                throw (error as? CaptureError).map { StudioError($0.message) } ?? error
            }
            copied = true
        }
        do {
            let listing = try HistoryCommand.run(["list", project.path], tool: Studio.cli,
                                                 extensions: [Studio.projectExtension], validate: validate)
            guard let object = try JSONSerialization.jsonObject(with: Data(listing.utf8)) as? [String: Any],
                  let references = object["references"] as? [[String: String]] else {
                throw StudioError("Could not read the project's linked captures.")
            }
            // Reimporting the same verified bundle is a no-op. A prefix collision
            // must never replace another capture or a different kind of asset.
            let names = [role(captureId: manifest.captureId), "capture-" + manifest.captureId.lowercased()]
            var available: HistoryReference?
            for name in names {
                let candidate = try HistoryReference.make(file: destination, relativeTo: project, kind: kind, role: name)
                if let prior = references.first(where: { $0["role"] == name }) {
                    if prior["kind"] == kind, prior["path"] == candidate.path, prior["sha256"] == candidate.sha256 {
                        return candidate
                    }
                } else if available == nil { available = candidate }
            }
            guard let available else { throw StudioError("Both capture roles are in use. Check the project's linked assets.") }
            _ = try HistoryCommand.run(["link", project.path, "--kind", kind, "--role", available.role, "--file", destination.path],
                                       tool: Studio.cli, extensions: [Studio.projectExtension], validate: validate)
            return available
        } catch {
            if copied { try? manager.removeItem(at: destination) }
            throw error
        }
    }
}
