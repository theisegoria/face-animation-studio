import Foundation
import simd
import CompanionFormat

/// Turns live frames from Face Capture into the studio's 61 channels, one frame at a time.
/// The first tracked frame is the rest pose, as the neutral window is for a recorded take.
public struct LivePose: Sendable {
    private var rest: simd_quatf?
    public private(set) var values = [Float](repeating: 0, count: 61)
    public private(set) var received = 0
    /// Frames that never arrived, judged by the sequence numbers.
    public private(set) var missed = 0
    private var last: Int?

    public init() {
        values[57] = 1
        values[60] = 1
    }

    /// Forgets the rest pose: the next tracked frame becomes it.
    public mutating func recenter() { rest = nil }

    @discardableResult public mutating func apply(sequence: Int, _ frame: FaceFrame) -> [Float] {
        if let last, sequence > last + 1 { missed += sequence - last - 1 }
        last = max(last ?? sequence, sequence)
        received += 1
        guard frame.isTracked else { return values }
        let rotation = CaptureImport.rotation(frame.head)
        let previous: SIMD3<Float> = rest == nil ? .zero : SIMD3(values[52], values[53], values[54])
        let base = rest ?? rotation
        rest = base
        let angles = CaptureImport.angles(simd_float3x3(base.inverse * rotation), near: previous)
        for slot in 0..<52 { values[slot] = min(1, max(0, frame.values[slot])) }
        values[52] = angles.x; values[53] = angles.y; values[54] = angles.z
        for (slot, eye) in [(55, frame.leftEye), (58, frame.rightEye)] {
            let gaze = CaptureImport.forward(SIMD3(eye.columns.2.x, eye.columns.2.y, eye.columns.2.z)).0
            values[slot] = gaze.x; values[slot+1] = gaze.y; values[slot+2] = gaze.z
        }
        return values
    }

    /// Handles one event frame from the link. Returns the answer to send back, if the event needs one.
    public mutating func handle(_ event: Data) throws -> Data? {
        do {
            switch try FaceLive.decode(event) {
            case .frame(let sequence, let frame): apply(sequence: sequence, frame); return nil
            case .ping(let id): return FaceLive.encode(.pong(id))
            case .pong: return nil
            }
        } catch let error as CaptureError { throw StudioError(error.message) }
    }
}

/// `capture-set`: the takes in a folder, listed for training.
public enum CaptureSet {
    public static let format = "io.github.theisegoria.faceanimationstudio.capture-set"
    public static let usage = "  capture-set <folder> --out <set.json>"

    struct Take: Codable, Equatable {
        var capture: String
        var captureId: String
        var manifestSHA256: String
        var text: String
        var language: String
        var emotion: String?
        var scriptLine: Int?
        var take: Int?
        var frames: Int
        var durationSeconds: Double
        var trackFrames: Int
        var untrackedFrames: Int
        var gaps: Int
        var neutral: FaceCaptureStudio.Window
        var device: String
        var capabilities: [String]
        var audio: String?
        var words: [WordTiming]?
        /// A `<name>.speech-info.json` beside the capture, when the owner has supplied one.
        var speechInfo: String?
    }

    struct Listing: Codable, Equatable {
        var format: String
        var formatVersion: Int
        var takes: [Take]
        var skipped: [Skipped]
    }

    struct Skipped: Codable, Equatable {
        var capture: String
        var reason: String
    }

    /// Both names are timing inputs, even when the capture does not have a transcript yet.
    static func isTimingDestination(_ output: URL) -> Bool {
        guard output.pathExtension.lowercased() == "json" else { return false }
        let stem = output.deletingPathExtension()
        var candidates = [stem]
        if stem.pathExtension.lowercased() == "speech-info" { candidates.append(stem.deletingPathExtension()) }
        return candidates.contains {
            FileManager.default.fileExists(atPath:$0.appendingPathExtension(FaceCapture.fileExtension).path)
        }
    }

    /// The viewer used to suggest A.json for an animation beside A.facecapture.
    /// Ignore only a verified track in that fallback slot. Explicit timing wins
    /// and malformed timing still sends the take to the skipped list.
    private static func timingFile(beside bundle: URL) throws -> URL? {
        let folder = bundle.deletingLastPathComponent()
        let name = bundle.deletingPathExtension().lastPathComponent
        let explicit = folder.appendingPathComponent(name + ".speech-info.json")
        let fallback = folder.appendingPathComponent(name + ".json")
        let fm = FileManager.default
        guard let url = [explicit,fallback].first(where:{ fm.fileExists(atPath:$0.path) }) else { return nil }
        let data = try Data(contentsOf:url)
        do {
            try JSONDecoder().decode(Speech.self,from:data).validate()
            return url
        } catch {
            guard url == fallback, let track = try? JSONDecoder().decode(Track.self,from:data),
                  (try? track.encoded()) != nil else { throw error }
            return nil
        }
    }

    /// Lists every `.facecapture` under `folder`. Paths in the result are relative to the folder that holds `set.json`.
    static func list(_ folder: URL, relativeTo base: URL) throws -> Listing {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw StudioError("\(folder.lastPathComponent) is not a folder.")
        }
        func relative(_ url: URL) -> String {
            let from = base.standardizedFileURL.pathComponents, to = url.standardizedFileURL.pathComponents
            var shared = 0
            while shared < min(from.count, to.count), from[shared] == to[shared] { shared += 1 }
            return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
        }
        var bundles = [URL]()
        if let walker = fm.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in walker where url.pathExtension == FaceCapture.fileExtension {
                bundles.append(url)
                walker.skipDescendants()
            }
        }
        var takes = [Take](), skipped = [Skipped]()
        for bundle in bundles.sorted(by: { $0.path < $1.path }) {
            do {
                let capture = try FaceCapture.read(bundle)
                let report = try CaptureImport.convert(capture).report
                let timing = try timingFile(beside:bundle)
                takes.append(Take(capture: relative(bundle), captureId: capture.manifest.captureId,
                                  manifestSHA256: CaptureBundle.sha256(try Data(contentsOf: bundle.appendingPathComponent(CaptureBundle.manifestName))),
                                  text: capture.studio.prompt.text, language: capture.studio.prompt.language,
                                  emotion: capture.studio.prompt.emotion, scriptLine: capture.studio.prompt.scriptLine,
                                  take: capture.studio.take, frames: capture.frames.count, durationSeconds: capture.studio.durationSeconds,
                                  trackFrames: report.outputFrames, untrackedFrames: report.untrackedFrames, gaps: report.gaps.count,
                                  neutral: capture.studio.neutral, device: capture.manifest.device.model,
                                  capabilities: capture.manifest.device.capabilities,
                                  audio: capture.speech == nil ? nil : relative(bundle.appendingPathComponent(FaceCapture.speechFile)),
                                  words: capture.words, speechInfo: timing.map(relative)))
            } catch {
                skipped.append(Skipped(capture: relative(bundle), reason: (error as? CaptureError)?.message ?? error.localizedDescription))
            }
        }
        return Listing(format: format, formatVersion: 1, takes: takes, skipped: skipped)
    }

    public static func run(_ arguments: [String]) throws -> String {
        guard arguments.count == 4, arguments[0] == "capture-set", arguments[2] == "--out" else { throw StudioError("Usage:\n\(usage)") }
        let output = URL(fileURLWithPath: arguments[3]).absoluteURL.standardizedFileURL
        guard output.pathExtension.lowercased() == "json" else { throw StudioError("Choose a .json file for the set.") }
        let fm = FileManager.default
        let parent = output.deletingLastPathComponent().resolvingSymlinksInPath()
        guard !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix("." + FaceCapture.fileExtension) }),
              !isTimingDestination(output) else {
            throw StudioError("Choose a set name outside capture bundles and distinct from the takes' speech timing files.")
        }
        let refreshing = fm.fileExists(atPath: output.path)
        if refreshing {
            let attributes = try output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                  let prior = try? JSONDecoder().decode(Listing.self, from: Data(contentsOf: output)),
                  prior.format == format, prior.formatVersion == 1 else {
                throw StudioError("Choose a new JSON file or an existing capture set to refresh.")
            }
        }
        let listing = try list(URL(fileURLWithPath: arguments[1]).absoluteURL.standardizedFileURL, relativeTo: output.deletingLastPathComponent())
        guard !listing.takes.isEmpty || !listing.skipped.isEmpty else { throw StudioError("No .facecapture bundles were found.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try (try encoder.encode(listing) + Data([10])).write(to: output, options: refreshing ? .atomic : .withoutOverwriting)
        let seconds = listing.takes.reduce(0) { $0 + $1.durationSeconds }
        var lines = [String(format: "%d takes, %.1f s, %d with speech timing, %d with words → %@", listing.takes.count, seconds,
                            listing.takes.filter { $0.speechInfo != nil }.count, listing.takes.filter { $0.words != nil }.count, output.lastPathComponent)]
        lines += listing.skipped.map { "Skipped \($0.capture): \($0.reason)" }
        return lines.joined(separator: "\n")
    }
}
