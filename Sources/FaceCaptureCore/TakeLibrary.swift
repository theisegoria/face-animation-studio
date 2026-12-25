import Foundation
import CompanionFormat

/// One line of the script the user reads from.
public struct ScriptLine: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var language: String
    public var emotion: String?
    public init(id: UUID = UUID(), text: String, language: String = "en", emotion: String? = nil) {
        self.id = id; self.text = text; self.language = language; self.emotion = emotion
    }

    public func prompt(at number: Int) -> FaceCaptureStudio.Prompt {
        .init(text: text, language: language, emotion: emotion, scriptLine: number)
    }
}

public enum Script {
    public static let maximumLines = 2000

    /// Check the whole script before changing it. Multiple smaller imports
    /// must respect the same limit as one paste.
    public static func appending(_ incoming: [ScriptLine], to lines: [ScriptLine]) throws -> [ScriptLine] {
        guard incoming.count <= maximumLines - lines.count else {
            throw CaptureError("A script holds at most \(maximumLines) lines. This script already has \(lines.count).")
        }
        return lines + incoming
    }

    /// Lines from pasted or imported text: one line each, or the `text` of NPCVoice speech-info JSON.
    public static func lines(from data: Data, language: String = "en") throws -> [ScriptLine] {
        if let object = try? JSONSerialization.jsonObject(with: data) {
            var found = [(String, String?)]()
            func visit(_ value: Any) {
                if let dictionary = value as? [String: Any] {
                    if let text = dictionary["text"] as? String {
                        found.append((text, dictionary["emotion"] as? String))
                    } else {
                        for key in dictionary.keys.sorted() { if let child = dictionary[key] { visit(child) } }
                    }
                } else if let array = value as? [Any] { array.forEach(visit) }
            }
            visit(object)
            let lines = found.compactMap { text, emotion -> ScriptLine? in
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return nil }
                return ScriptLine(text: clean, language: guess(clean, default: language),
                                  emotion: emotion.flatMap { FaceCapture.emotions.contains($0) ? $0 : nil })
            }
            guard !lines.isEmpty else { throw CaptureError("The JSON file has no text field to read.") }
            guard lines.count <= maximumLines else { throw CaptureError("A script holds at most \(maximumLines) lines.") }
            return lines
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CaptureError("The script is not UTF-8 text.")
        }
        return try lines(from: text, language: language)
    }

    public static func lines(from text: String, language: String = "en") throws -> [ScriptLine] {
        var lines = [ScriptLine]()
        var rest = text[...]
        while !rest.isEmpty {
            let raw = rest.prefix { !$0.isNewline }
            rest = rest[raw.endIndex...].drop(while: \.isNewline)
            let clean = raw.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { continue }
            guard lines.count < maximumLines else { throw CaptureError("A script holds at most \(maximumLines) lines.") }
            lines.append(ScriptLine(text: clean, language: guess(clean, default: language)))
        }
        return lines
    }

    /// Kana or kanji in a line marks it Japanese. Anything else keeps the default.
    public static func guess(_ text: String, default language: String) -> String {
        let japanese = text.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value)
        }
        return japanese ? "ja" : language
    }

    public static func locale(for language: String) -> String { language == "ja" ? "ja-JP" : "en-US" }
}

/// A capture on this device, read from its manifest alone.
public struct TakeSummary: Sendable, Equatable, Identifiable {
    public let url: URL
    public let captureId: String
    public let createdAt: String
    public let prompt: FaceCaptureStudio.Prompt
    public let take: Int?
    public let durationSeconds: Double
    public let frameCount: Int
    public let droppedFrames: Int
    public let bytes: Int
    public let hasAudio: Bool
    public let hasWords: Bool
    // Include the exact manifest in equality checks before deleting a reviewed take.
    let manifestDigest: String
    public var id: String { url.lastPathComponent }
}

/// The folder of captures in the app's Documents.
public struct TakeLibrary: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    public func summary(of bundle: URL) throws -> TakeSummary {
        let bytes = try CaptureBundle.manifestData(at: bundle)
        let manifest = try CaptureBundle.manifest(bytes, format: FaceCapture.format,
                                                  maximumVersion: FaceCapture.formatVersion)
        let studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        if let take = studio.take, !(1..<Int.max).contains(take) {
            throw CaptureError("The recording has an invalid take number.")
        }
        // One spelling of the URL, whether or not the caller's had a trailing slash.
        let bundle = URL(fileURLWithPath: bundle.path, isDirectory: true)
        return TakeSummary(url: bundle, captureId: manifest.captureId, createdAt: manifest.createdAt, prompt: studio.prompt,
                           take: studio.take, durationSeconds: studio.durationSeconds, frameCount: studio.frameCount,
                           droppedFrames: studio.droppedFrames ?? 0,
                           bytes: manifest.files.reduce(bytes.count) { $0 + $1.bytes },
                           hasAudio: studio.audio != nil,
                           hasWords: manifest.files.contains { $0.path == FaceCapture.wordsFile },
                           manifestDigest: CaptureBundle.sha256(bytes))
    }

    /// Captures on this device, newest first. A folder that is not a valid capture is skipped.
    public func takes() -> [TakeSummary] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && $0.hasSuffix("." + FaceCapture.fileExtension) }
            .compactMap { try? summary(of: directory.appendingPathComponent($0)) }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    public var bytesUsed: Int { takes().reduce(0) { $0 + $1.bytes } }

    /// List only stopped takes with a readable checkpoint owned by this folder.
    /// Capture is still streaming if no manifest has been written.
    public func interruptedTakes() -> [TakeSummary] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> TakeSummary? in
            guard name.hasPrefix(".recording-"),
                  let id = UUID(uuidString: String(name.dropFirst(".recording-".count))),
                  let take = try? summary(of: directory.appendingPathComponent(name, isDirectory: true)),
                  take.captureId == id.uuidString, take.frameCount > 0 else { return nil }
            return take
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    private static let allowed = [
        FaceCapture.framesFile: FaceCapture.Role.frames, FaceCapture.audioFile: FaceCapture.Role.audio,
        FaceCapture.speechFile: FaceCapture.Role.speech, FaceCapture.wordsFile: FaceCapture.Role.words
    ]

    /// Check payloads off the main thread. A recovery must never promote extra
    /// files in the staging folder to a shareable capture.
    static func validateCheckpoint(at folder: URL, id: UUID, recovering: Bool) throws -> Data? {
        var manifest = try CaptureBundle.manifest(at: folder, format: FaceCapture.format,
                                                  maximumVersion: FaceCapture.formatVersion)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var resolved: Data?
        if let value = manifest.unknown.removeValue(forKey: TakeRecorder.pendingFileKey) {
            let pending = try value.unwrap(CaptureManifest.File.self)
            guard recovering, [FaceCapture.speechFile, FaceCapture.wordsFile].contains(pending.path),
                  pending.role == Self.allowed[pending.path], !manifest.files.contains(where: { $0.path == pending.path }) else {
                throw CaptureError("A recording update was interrupted. Check the Library before saving.")
            }
            // Either the file was never installed, or it must match the digest
            // recorded before the write. Never infer ownership from its name.
            if files.contains(pending.path) { manifest.files.append(pending) }
            let bytes = try CaptureJSON.encode(manifest)
            manifest = try CaptureBundle.manifest(bytes, format: FaceCapture.format,
                                                   maximumVersion: FaceCapture.formatVersion)
            resolved = bytes
        }
        let paths = Set(manifest.files.map(\.path))
        let studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        guard manifest.captureId == id.uuidString, folder.lastPathComponent == ".recording-" + id.uuidString,
              paths.contains(FaceCapture.framesFile), paths.contains(FaceCapture.audioFile) == (studio.audio != nil),
              manifest.files.allSatisfy({ Self.allowed[$0.path] == $0.role }),
              Set(files) == paths.union([CaptureBundle.manifestName]) else {
            throw CaptureError("The recording folder has unexpected or missing files. It was left in place.")
        }
        try CaptureBundle.verifyFiles(of: manifest, at: folder)
        guard recovering else { return nil }
        let frames = try Data(contentsOf: folder.appendingPathComponent(FaceCapture.framesFile), options: .alwaysMapped)
        var count = 0, duration = 0.0, first: Double?
        try FaceFrameFile.visit(frames) { frame in
            if first == nil { first = frame.timestamp }
            duration = frame.timestamp - (first ?? frame.timestamp)
            count += 1
        }
        guard count > 0, count == studio.frameCount, abs(duration - studio.durationSeconds) <= 0.001 else {
            throw CaptureError("The recording does not match its saved frame count or duration.")
        }
        return resolved
    }

    /// A recovered retake is a separate take. Only the live retake flow can
    /// authorize replacing the recording the user originally reviewed.
    public func recover(_ take: TakeSummary) throws -> TakeSummary {
        guard let id = UUID(uuidString: take.captureId), take.id == ".recording-" + id.uuidString,
              take.url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              try summary(of: take.url) == take else {
            throw CaptureError("The recording changed. Refresh the Library before recovering it.")
        }
        let resolved = try Self.validateCheckpoint(at: take.url, id: id, recovering: true)
        let target = directory.appendingPathComponent("Recovered-" + id.uuidString)
            .appendingPathExtension(FaceCapture.fileExtension)
        guard try summary(of: take.url) == take else { throw CaptureError("The recording changed during recovery.") }
        if let resolved {
            let manifest = take.url.appendingPathComponent(CaptureBundle.manifestName)
            try resolved.write(to: manifest, options: .atomic)
            TakeRecorder.protect(manifest)
        }
        try TakeRecorder.publish(take.url, to: target)
        return try summary(of: target)
    }

    /// The next take number for a script line, counting what is already on this device.
    public func nextTake(line: Int) -> Int {
        ((takes() + interruptedTakes()).filter { $0.prompt.scriptLine == line }.compactMap(\.take).max() ?? 0) + 1
    }

    /// A file name for a new take that no existing capture uses.
    public func name(line: Int?, take: Int, date: Date = Date()) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let base = "Face-" + format.string(from: date) + (line.map { "-L\($0)" } ?? "") + "-T\(take)"
        var name = base, suffix = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + "." + FaceCapture.fileExtension).path) {
            name = base + "-\(suffix)"
            suffix += 1
        }
        return name
    }

    /// Verify the revision selected by the user. The importer understands
    /// additional roles, but the phone must never share or delete an unknown file.
    private func checked(_ take: TakeSummary, deleting: Bool = false) throws -> CaptureManifest {
        let fm = FileManager.default
        guard take.url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              take.url.pathExtension == FaceCapture.fileExtension, !take.id.hasPrefix("."),
              try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CaptureError("This take is not in the recording library.")
        }
        let bytes = try CaptureBundle.manifestData(at: take.url)
        guard CaptureBundle.sha256(bytes) == take.manifestDigest else {
            throw CaptureError("The recording changed. Reopen it from Library.")
        }
        let manifest = try CaptureBundle.manifest(bytes, format: FaceCapture.format, maximumVersion: FaceCapture.formatVersion)
        let paths = Set(manifest.files.map(\.path))
        let studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        guard paths.contains(FaceCapture.framesFile), paths.contains(FaceCapture.audioFile) == (studio.audio != nil),
              manifest.files.allSatisfy({ Self.allowed[$0.path] == $0.role }) else {
            throw CaptureError("This recording has missing or unsupported files. Inspect it in Files.")
        }
        try Task.checkCancellation()
        try CaptureBundle.verifyFiles(of: manifest, at: take.url)
        guard try summary(of: take.url) == take else { throw CaptureError("The recording changed. Reopen it from Library.") }
        if deleting {
            let contents = try fm.contentsOfDirectory(atPath: take.url.path)
            guard Set(contents) == paths.union([CaptureBundle.manifestName]) else {
                throw CaptureError("The take contains other files. Move them out in Files before deleting the take.")
            }
        }
        return manifest
    }

    public func review(_ take: TakeSummary) throws -> TakeReview {
        // A recording in Files can be shortened or replaced while the player is
        // using it. Only map private, verified bytes for the lifetime of review.
        let copy = try snapshot(take)
        defer { withExtendedLifetime(copy) {} }
        let manifest = try CaptureBundle.manifest(at: copy.url, format: FaceCapture.format,
                                                  maximumVersion: FaceCapture.formatVersion)
        return try TakeReview(folder: copy.url, manifest: manifest)
    }

    /// A short-lived, protected copy of only the approved payloads. Never
    /// hand the mutable Documents folder directly to an external recipient.
    public func snapshot(_ take: TakeSummary) throws -> TakeSnapshot {
        let manifest = try checked(take)
        let snapshot = try TakeSnapshot(name: take.id)
        for name in [CaptureBundle.manifestName] + manifest.files.map(\.path) {
            try Task.checkCancellation()
            let file = snapshot.url.appendingPathComponent(name)
            try FileManager.default.copyItem(at: take.url.appendingPathComponent(name), to: file)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CaptureError("The recording changed while preparing the copy.")
            }
            TakeRecorder.protect(file)
        }
        guard try CaptureBundle.sha256(CaptureBundle.manifestData(at: snapshot.url)) == take.manifestDigest else {
            throw CaptureError("The recording changed while preparing the copy.")
        }
        try CaptureBundle.verifyFiles(of: manifest, at: snapshot.url)
        return snapshot
    }

    public func delete(_ take: TakeSummary) throws { try delete([take]) }

    public func delete(_ selection: [TakeSummary]) throws {
        guard Set(selection.map(\.id)).count == selection.count else {
            throw CaptureError("The same take was selected twice.")
        }
        if selection.count > 1 {
            for take in selection { _ = try checked(take, deleting: true) }
        }
        for take in selection {
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: take.url, options: .forDeleting, error: &coordinationError) { url in
                result = Result {
                    guard url.standardizedFileURL.path == take.url.standardizedFileURL.path else {
                        throw CaptureError("The recording moved. Reopen Library.")
                    }
                    _ = try checked(take, deleting: true)
                    try FileManager.default.removeItem(at: take.url)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CaptureError("The recording could not be deleted.") }
            try result.get()
        }
    }

    /// The recorder writes a retake under a fresh name. Keep the old bundle until
    /// the new one is durable and its payload checks out, even after an interruption.
    public func finishRetake(of original: TakeSummary, with replacement: TakeSummary) throws {
        let folder = directory.standardizedFileURL.path
        guard original.url.deletingLastPathComponent().standardizedFileURL.path == folder,
              replacement.url.deletingLastPathComponent().standardizedFileURL.path == folder,
              original.id != replacement.id, original.captureId != replacement.captureId,
              original.prompt == replacement.prompt, original.take != nil, original.take == replacement.take,
              replacement.frameCount > 0, !original.hasAudio || replacement.hasAudio else {
            throw CaptureError("The new recording does not match the original take. Check both in the Library.")
        }
        let manifest = try CaptureBundle.manifest(at: replacement.url, format: FaceCapture.format,
                                                   maximumVersion: FaceCapture.formatVersion)
        guard manifest.files.contains(where: { $0.path == FaceCapture.framesFile }),
              !replacement.hasAudio || manifest.files.contains(where: { $0.path == FaceCapture.audioFile }) else {
            throw CaptureError("The retake is missing recording data.")
        }
        try CaptureBundle.verifyFiles(of: manifest, at: replacement.url)
        let studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        let data = try Data(contentsOf: replacement.url.appendingPathComponent(FaceCapture.framesFile),
                            options: .alwaysMapped)
        var first: Double?
        var span = 0.0, count = 0
        var trackedReading = false
        try FaceFrameFile.visit(data) { frame in
            if first == nil { first = frame.timestamp }
            span = frame.timestamp - (first ?? frame.timestamp)
            count += 1
            if frame.isTracked && span > studio.neutral.end { trackedReading = true }
        }
        guard trackedReading, count == studio.frameCount, abs(span - studio.durationSeconds) <= 0.001,
              (1...600_000_000).contains((span * 1_000_000).rounded()) else {
            throw CaptureError("The retake needs a tracked reading after the countdown and must fit a 10-minute track. Both takes were kept.")
        }
        guard try summary(of: replacement.url) == replacement else {
            throw CaptureError("A recording changed while saving. Check the Library.")
        }
        try delete(original)
    }

    /// Delete saved recordings only. Never remove pending, unreadable or unrelated entries.
    @discardableResult public func deleteAll() throws -> Int {
        let selection = takes()
        try delete(selection)
        return selection.count
    }
}

/// Hold this object until the share sheet or paired transfer completes.
public final class TakeSnapshot: Sendable, Identifiable {
    public let id = UUID()
    public let url: URL
    private let root: URL

    fileprivate init(name: String) throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("FaceShare-" + id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TakeRecorder.protect(folder)
        let destination = folder.appendingPathComponent(name, isDirectory: true)
        do { try fm.createDirectory(at: destination, withIntermediateDirectories: false) }
        catch { try? fm.removeItem(at: folder); throw error }
        TakeRecorder.protect(destination)
        root = folder
        url = destination
    }

    deinit { try? FileManager.default.removeItem(at: root) }
}
