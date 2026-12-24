import Foundation
import CryptoKit

/// `manifest.json` of a capture bundle: the fields every studio companion app shares.
public struct CaptureManifest: Codable, Sendable, Equatable {
    public struct App: Codable, Sendable, Equatable {
        public var name, version, build: String
        public init(name: String, version: String, build: String) {
            self.name = name; self.version = version; self.build = build
        }
    }
    public struct Device: Codable, Sendable, Equatable {
        /// The model identifier, for example `iPhone17,1`. Never a marketing name.
        public var model: String
        public var systemVersion: String
        public var capabilities: [String]
        public init(model: String, systemVersion: String, capabilities: [String]) {
            self.model = model; self.systemVersion = systemVersion; self.capabilities = capabilities
        }
    }
    public struct Clock: Codable, Sendable, Equatable {
        public var source, unit: String
        /// Which path delivered the audio, when a capture has audio.
        public var audio: String?
        public init(source: String, unit: String, audio: String? = nil) {
            self.source = source; self.unit = unit; self.audio = audio
        }
    }
    public struct File: Codable, Sendable, Equatable {
        public var path, role: String
        public var bytes: Int
        public var sha256: String
        public init(path: String, role: String, bytes: Int, sha256: String) {
            self.path = path; self.role = role; self.bytes = bytes; self.sha256 = sha256
        }
    }

    public var format: String
    public var formatVersion: Int
    public var captureId: String
    public var createdAt: String
    public var app: App
    public var device: Device
    public var clock: Clock
    public var files: [File]
    public var notes: String?
    public var studio: JSONValue
    /// Top-level fields this version does not know. They are kept and ignored.
    public var unknown: [String: JSONValue]

    public init(format: String, formatVersion: Int, captureId: String, createdAt: String, app: App,
                device: Device, clock: Clock, files: [File], notes: String? = nil, studio: JSONValue,
                unknown: [String: JSONValue] = [:]) {
        self.format = format; self.formatVersion = formatVersion; self.captureId = captureId
        self.createdAt = createdAt; self.app = app; self.device = device; self.clock = clock
        self.files = files; self.notes = notes; self.studio = studio; self.unknown = unknown
    }

    private static let known: Set<String> = ["format", "formatVersion", "captureId", "createdAt", "app",
                                             "device", "clock", "files", "notes", "studio"]

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: AnyKey.self)
        func key(_ name: String) -> AnyKey { AnyKey(name) }
        format = try fields.decode(String.self, forKey: key("format"))
        formatVersion = try fields.decode(Int.self, forKey: key("formatVersion"))
        captureId = try fields.decode(String.self, forKey: key("captureId"))
        createdAt = try fields.decode(String.self, forKey: key("createdAt"))
        app = try fields.decode(App.self, forKey: key("app"))
        device = try fields.decode(Device.self, forKey: key("device"))
        clock = try fields.decode(Clock.self, forKey: key("clock"))
        files = try fields.decode([File].self, forKey: key("files"))
        notes = try fields.decodeIfPresent(String.self, forKey: key("notes"))
        studio = try fields.decode(JSONValue.self, forKey: key("studio"))
        var rest = [String: JSONValue]()
        for field in fields.allKeys where !Self.known.contains(field.stringValue) {
            rest[field.stringValue] = try fields.decode(JSONValue.self, forKey: field)
        }
        unknown = rest
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: AnyKey.self)
        for (name, value) in unknown where !Self.known.contains(name) {
            try fields.encode(value, forKey: AnyKey(name))
        }
        try fields.encode(format, forKey: AnyKey("format"))
        try fields.encode(formatVersion, forKey: AnyKey("formatVersion"))
        try fields.encode(captureId, forKey: AnyKey("captureId"))
        try fields.encode(createdAt, forKey: AnyKey("createdAt"))
        try fields.encode(app, forKey: AnyKey("app"))
        try fields.encode(device, forKey: AnyKey("device"))
        try fields.encode(clock, forKey: AnyKey("clock"))
        try fields.encode(files, forKey: AnyKey("files"))
        try fields.encodeIfPresent(notes, forKey: AnyKey("notes"))
        try fields.encode(studio, forKey: AnyKey("studio"))
    }
}

/// The rules every capture bundle follows, whatever the studio.
public enum CaptureBundle {
    public static let manifestName = "manifest.json"
    /// Studio Link's payload cap, which a bundle may not exceed.
    public static let maximumBytes = 1 << 30

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes a file in pieces, so a large payload is never held in memory.
    public static func sha256(file: URL) throws -> (bytes: Int, sha256: String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var total = 0
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
            hash.update(data: piece)
            total += piece.count
        }
        return (total, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    public static func isSafe(path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 255, !path.hasPrefix("/"), !path.contains("\\"),
              path.lowercased() != manifestName, path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".")
        }
    }

    private static func regularFile(_ path: String, in bundle: URL) throws -> (url: URL, size: Int) {
        var parent = URL(fileURLWithPath: bundle.path, isDirectory: true)
        for component in path.split(separator: "/") {
            let directory = try parent.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard directory.isDirectory == true, directory.isSymbolicLink == false else {
                throw CaptureError("Capture folders cannot be symbolic links.")
            }
            parent.appendPathComponent(String(component))
        }
        let file = try parent.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard file.isRegularFile == true, file.isSymbolicLink == false, let size = file.fileSize else {
            throw CaptureError("Expected a regular file at \(path).")
        }
        return (parent, size)
    }

    /// The exact bytes used for storage accounting, decoding and transfer.
    public static func manifestData(at bundle: URL) throws -> Data {
        guard let file = try? regularFile(manifestName, in: bundle), file.size <= maximumBytes,
              let data = try? Data(contentsOf: file.url, options: .mappedIfSafe), data.count == file.size else {
            throw CaptureError("The capture has no manifest.json.")
        }
        return data
    }

    /// Reads and decodes a bundle's manifest, checking the format name and version.
    public static func manifest(at bundle: URL, format: String, maximumVersion: Int) throws -> CaptureManifest {
        try manifest(manifestData(at: bundle), format: format, maximumVersion: maximumVersion)
    }

    public static func manifest(_ data: Data, format: String, maximumVersion: Int) throws -> CaptureManifest {
        // The version is checked before the rest, so a newer layout is named as such.
        struct Head: Decodable { let format: String?; let formatVersion: Int? }
        guard let head = try? JSONDecoder().decode(Head.self, from: data), let name = head.format,
              let version = head.formatVersion else {
            throw CaptureError("The capture manifest is not valid JSON with a format and formatVersion.")
        }
        guard name == format else {
            throw CaptureError("The capture format is \(name), not \(format).")
        }
        guard version <= maximumVersion else {
            throw CaptureError("The capture uses formatVersion \(version), but this importer reads up to formatVersion \(maximumVersion). Update the studio.")
        }
        guard version >= 1 else { throw CaptureError("The capture formatVersion \(version) is not valid.") }
        let manifest: CaptureManifest
        do { manifest = try JSONDecoder().decode(CaptureManifest.self, from: data) }
        catch { throw CaptureError("The capture manifest is missing a required field: \(describe(error))") }
        guard UUID(uuidString: manifest.captureId) != nil else {
            throw CaptureError("The capture manifest captureId is not a UUID.")
        }
        var seen = Set<String>()
        var total = data.count
        for file in manifest.files {
            guard isSafe(path: file.path), seen.insert(file.path.lowercased()).inserted else {
                throw CaptureError("The capture manifest names an unsafe or repeated file path: \(file.path)")
            }
            guard file.bytes >= 0, file.sha256.utf8.count == 64,
                  file.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw CaptureError("The capture manifest entry for \(file.path) needs a size and a lowercase SHA-256.")
            }
            let (next, overflow) = total.addingReportingOverflow(file.bytes)
            guard !overflow else { throw CaptureError("The capture is above the 1 GiB limit.") }
            total = next
        }
        guard total <= maximumBytes else {
            throw CaptureError("The capture is \(total) bytes, above the 1 GiB limit.")
        }
        return manifest
    }

    /// Checks that every file the manifest names is present with the stated size and hash.
    public static func verifyFiles(of manifest: CaptureManifest, at bundle: URL) throws {
        for file in manifest.files {
            guard isSafe(path: file.path), let source = try? regularFile(file.path, in: bundle) else {
                throw CaptureError("The capture is missing \(file.path).")
            }
            guard source.size == file.bytes else {
                throw CaptureError("\(file.path) is \(source.size) bytes, but the manifest says \(file.bytes).")
            }
            guard let actual = try? sha256(file: source.url) else {
                throw CaptureError("The capture is missing \(file.path).")
            }
            guard actual.bytes == file.bytes else {
                throw CaptureError("\(file.path) is \(actual.bytes) bytes, but the manifest says \(file.bytes).")
            }
            guard actual.sha256 == file.sha256 else {
                throw CaptureError("SHA-256 mismatch for \(file.path): the file does not match the manifest.")
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): return key.stringValue
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            return context.codingPath.map(\.stringValue).joined(separator: ".")
        default: return error.localizedDescription
        }
    }

    /// RFC 3339 in UTC with whole seconds.
    public static func timestamp(_ date: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        format.timeZone = TimeZone(identifier: "UTC")
        return format.string(from: date)
    }
}
