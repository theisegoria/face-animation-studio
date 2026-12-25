import Foundation

/// A timed word from on-device speech recognition, in seconds from the first frame.
public struct WordTiming: Codable, Sendable, Equatable {
    public var word: String
    public var start, end: Double
    public var confidence: Double
    public init(word: String, start: Double, end: Double, confidence: Double) {
        self.word = word; self.start = start; self.end = end; self.confidence = confidence
    }
}

/// The `studio` object of a `.facecapture` manifest.
public struct FaceCaptureStudio: Codable, Sendable, Equatable {
    public struct Prompt: Codable, Sendable, Hashable {
        public var text: String
        public var language: String
        public var emotion: String?
        public var scriptLine: Int?
        public init(text: String, language: String, emotion: String? = nil, scriptLine: Int? = nil) {
            self.text = text; self.language = language; self.emotion = emotion; self.scriptLine = scriptLine
        }
    }
    public struct Window: Codable, Sendable, Equatable {
        public var start, end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
    }
    public struct VideoFormat: Codable, Sendable, Equatable {
        public var fps, width, height: Int
        public init(fps: Int, width: Int, height: Int) { self.fps = fps; self.width = width; self.height = height }
    }
    public struct Audio: Codable, Sendable, Equatable {
        public var sampleRate, channels: Int
        /// Capture-clock time of the first sample of `audio.wav`.
        public var firstSampleTime: Double
        public init(sampleRate: Int, channels: Int, firstSampleTime: Double) {
            self.sampleRate = sampleRate; self.channels = channels; self.firstSampleTime = firstSampleTime
        }
    }

    public var prompt: Prompt
    public var frameCount: Int
    public var durationSeconds: Double
    public var neutral: Window
    public var videoFormat: VideoFormat
    public var audio: Audio?
    public var blendShapeNames: [String]
    /// Take number for this script line, starting at 1.
    public var take: Int?
    /// Frames the phone could not write in time. Zero for a clean take.
    public var droppedFrames: Int?

    public init(prompt: Prompt, frameCount: Int, durationSeconds: Double, neutral: Window, videoFormat: VideoFormat,
                audio: Audio?, blendShapeNames: [String] = FaceFrame.blendShapeNames, take: Int? = nil,
                droppedFrames: Int? = nil) {
        self.prompt = prompt; self.frameCount = frameCount; self.durationSeconds = durationSeconds
        self.neutral = neutral; self.videoFormat = videoFormat; self.audio = audio
        self.blendShapeNames = blendShapeNames; self.take = take; self.droppedFrames = droppedFrames
    }
}

/// A `.facecapture` bundle held in memory: the manifest, every frame and the audio files.
public struct FaceCapture: Sendable, Equatable {
    public static let format = "io.github.theisegoria.facecapture"
    public static let formatVersion = 1
    public static let fileExtension = "facecapture"
    public static let emotions = ["neutral", "happy", "sad", "angry", "fear", "surprise", "disgust", "contempt",
                                  "pain", "exertion", "concentration", "fatigue"]
    public static let languages = ["en", "ja"]

    public enum Role {
        public static let frames = "frames", audio = "audio", speech = "speech", words = "words"
    }
    public static let framesFile = "frames.bin", audioFile = "audio.wav"
    public static let speechFile = "speech24k.wav", wordsFile = "words.json"

    public var manifest: CaptureManifest
    public var studio: FaceCaptureStudio
    public var frames: [FaceFrame]
    /// `audio.wav`: mono PCM16 at the device rate.
    public var audio: Data?
    /// `speech24k.wav`: mono 24 kHz PCM16, cut to the frame span.
    public var speech: Data?
    public var words: [WordTiming]?

    /// Builds a capture and its manifest. File sizes and hashes are filled in by `files()`.
    public init(captureId: UUID, createdAt: Date, app: CaptureManifest.App, device: CaptureManifest.Device,
                clock: CaptureManifest.Clock, notes: String? = nil, studio: FaceCaptureStudio, frames: [FaceFrame],
                audio: Data?, speech: Data?, words: [WordTiming]? = nil) throws {
        self.studio = studio
        self.frames = frames
        self.audio = audio
        self.speech = speech
        self.words = words
        manifest = CaptureManifest(format: Self.format, formatVersion: Self.formatVersion,
                                   captureId: captureId.uuidString, createdAt: CaptureBundle.timestamp(createdAt),
                                   app: app, device: device, clock: clock, files: [], notes: notes,
                                   studio: try JSONValue.wrap(studio))
        manifest.files = try payload().map(\.entry)
    }

    private func payload() throws -> [(entry: CaptureManifest.File, data: Data)] {
        var list: [(String, String, Data)] = [(Self.framesFile, Role.frames, FaceFrameFile.encode(frames))]
        if let audio { list.append((Self.audioFile, Role.audio, audio)) }
        if let speech { list.append((Self.speechFile, Role.speech, speech)) }
        if let words { list.append((Self.wordsFile, Role.words, try CaptureJSON.encode(words))) }
        return list.map { path, role, data in
            (CaptureManifest.File(path: path, role: role, bytes: data.count, sha256: CaptureBundle.sha256(data)), data)
        }
    }

    /// Every file of the bundle by name, with the manifest's sizes and hashes brought up to date.
    public func files() throws -> [(name: String, data: Data)] {
        var manifest = manifest
        // Unknown studio fields are kept: only the fields this version knows are replaced.
        var merged: [String: JSONValue] = [:]
        if case .object(let old) = manifest.studio { merged = old }
        if case .object(let new) = try JSONValue.wrap(studio) {
            let known = ["prompt", "frameCount", "durationSeconds", "neutral", "videoFormat", "audio",
                         "blendShapeNames", "take", "droppedFrames"]
            for key in known { merged[key] = new[key] }
        }
        manifest.studio = .object(merged)
        let payload = try payload()
        manifest.files = payload.map(\.entry)
        return [(CaptureBundle.manifestName, try CaptureJSON.encode(manifest))] + payload.map { ($0.entry.path, $0.data) }
    }

    /// Writes the bundle directory. An existing item at `url` is an error, never replaced.
    public func write(to url: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: url.path) else {
            throw CaptureError("\(url.lastPathComponent) already exists.")
        }
        let files = try files()
        let scratch = url.deletingLastPathComponent().appendingPathComponent(".capture-" + UUID().uuidString)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        do {
            for file in files {
                try file.data.write(to: scratch.appendingPathComponent(file.name))
            }
            try manager.moveItem(at: scratch, to: url)
        } catch {
            try? manager.removeItem(at: scratch)
            throw error
        }
    }

    /// Reads and fully validates a bundle. Any failure rejects the whole bundle.
    public static func read(_ url: URL) throws -> FaceCapture {
        let manifest = try CaptureBundle.manifest(at: url, format: format, maximumVersion: formatVersion)
        try CaptureBundle.verifyFiles(of: manifest, at: url)
        var data = [String: Data]()
        for file in manifest.files {
            data[file.path] = try Data(contentsOf: url.appendingPathComponent(file.path), options: .mappedIfSafe)
        }
        return try assemble(manifest, data)
    }

    /// Validates a bundle already in memory, as the link receiver holds it.
    public static func read(manifest bytes: Data, files: [String: Data]) throws -> FaceCapture {
        let manifest = try CaptureBundle.manifest(bytes, format: format, maximumVersion: formatVersion)
        for file in manifest.files {
            guard let data = files[file.path] else { throw CaptureError("The capture is missing \(file.path).") }
            guard data.count == file.bytes else {
                throw CaptureError("\(file.path) is \(data.count) bytes, but the manifest says \(file.bytes).")
            }
            guard CaptureBundle.sha256(data) == file.sha256 else {
                throw CaptureError("SHA-256 mismatch for \(file.path): the file does not match the manifest.")
            }
        }
        return try assemble(manifest, files)
    }

    private static func assemble(_ manifest: CaptureManifest, _ data: [String: Data]) throws -> FaceCapture {
        let studio: FaceCaptureStudio
        do { studio = try manifest.studio.unwrap(FaceCaptureStudio.self) }
        catch { throw CaptureError("The capture manifest studio section is missing a field: \(CaptureBundle.describe(error))") }
        func file(_ name: String, _ role: String) throws -> Data? {
            guard let entry = manifest.files.first(where: { $0.path == name }) else { return nil }
            guard entry.role == role else {
                throw CaptureError("\(name) has role \(entry.role), not \(role).")
            }
            return data[name]
        }
        guard let frameData = try file(framesFile, Role.frames) else {
            throw CaptureError("The capture has no frames.bin.")
        }
        let frames = try FaceFrameFile.decode(frameData)
        guard frames.count == studio.frameCount, !frames.isEmpty else {
            throw CaptureError("Frame count mismatch: the manifest says \(studio.frameCount) frames, but frames.bin holds \(frames.count).")
        }
        guard studio.blendShapeNames == FaceFrame.blendShapeNames else {
            throw CaptureError("The capture's blendShapeNames are not the 52 names in the expected order.")
        }
        let span = frames[frames.count-1].timestamp - frames[0].timestamp
        guard studio.durationSeconds.isFinite, abs(studio.durationSeconds - span) <= 0.001 else {
            throw CaptureError("The manifest duration is \(studio.durationSeconds) s, but the frames span \(span) s.")
        }
        guard studio.neutral.start.isFinite, studio.neutral.end.isFinite, studio.neutral.start >= 0,
              studio.neutral.end >= studio.neutral.start else {
            throw CaptureError("The neutral window is not a valid time range.")
        }
        guard languages.contains(studio.prompt.language) else {
            throw CaptureError("The prompt language \(studio.prompt.language) is not en or ja.")
        }
        if let emotion = studio.prompt.emotion, !emotions.contains(emotion) {
            throw CaptureError("The prompt emotion \(emotion) is not one of the studio's 12 names.")
        }
        guard studio.videoFormat.fps > 0 else { throw CaptureError("The video format has no frame rate.") }
        let audio = try file(audioFile, Role.audio), speech = try file(speechFile, Role.speech)
        if let audio {
            guard let info = studio.audio, info.channels == 1, info.firstSampleTime.isFinite else {
                throw CaptureError("audio.wav is present, but the manifest has no mono audio section.")
            }
            let wave = try WAV.decode(audio)
            guard wave.sampleRate == info.sampleRate else {
                throw CaptureError("audio.wav is \(wave.sampleRate) Hz, but the manifest says \(info.sampleRate) Hz.")
            }
        } else if studio.audio != nil {
            throw CaptureError("The manifest describes audio, but the capture has no audio.wav.")
        }
        if let speech {
            let wave = try WAV.decode(speech)
            guard wave.sampleRate == 24_000 else {
                throw CaptureError("speech24k.wav is \(wave.sampleRate) Hz, not 24,000 Hz.")
            }
        }
        var words: [WordTiming]?
        if let bytes = try file(wordsFile, Role.words) {
            guard let list = try? JSONDecoder().decode([WordTiming].self, from: bytes) else {
                throw CaptureError("words.json is not a list of word timings.")
            }
            var previous = 0.0
            for word in list {
                guard word.start.isFinite, word.end.isFinite, word.start >= previous, word.end >= word.start,
                      (0...1).contains(word.confidence) else {
                    throw CaptureError("words.json has a word with an invalid time or confidence: \(word.word)")
                }
                previous = word.start
            }
            words = list
        }
        var capture = self.init(manifest: manifest, studio: studio, frames: frames, audio: audio, speech: speech,
                                words: words)
        capture.manifest = manifest
        return capture
    }

    private init(manifest: CaptureManifest, studio: FaceCaptureStudio, frames: [FaceFrame], audio: Data?,
                 speech: Data?, words: [WordTiming]?) {
        self.manifest = manifest; self.studio = studio; self.frames = frames
        self.audio = audio; self.speech = speech; self.words = words
    }

    public var captureId: String { manifest.captureId }
    public var totalBytes: Int { manifest.files.reduce(0) { $0 + $1.bytes } }

    /// The 24 kHz copy the studio accepts with a line. Its sample zero, like a
    /// recognised word's time zero, is the first face frame, even for a late mic.
    public static func speechCopy(of samples: UnsafeBufferPointer<Int16>, sampleRate: Int, firstSampleTime: Double,
                                  from start: Double, to end: Double) -> Data {
        let outputRate = 24_000
        guard WAV.sampleRates.contains(sampleRate), firstSampleTime.isFinite, start.isFinite, end.isFinite, end > start else {
            return WAV.encode([], sampleRate: outputRate)
        }
        // Clip before resampling, preserving the existing filter at both ends of the recording.
        func boundary(_ time: Double) -> Int {
            let sample = ((time - firstSampleTime) * Double(sampleRate)).rounded()
            return Int(min(Double(samples.count), max(0, sample)))
        }
        let slice = UnsafeBufferPointer(rebasing: samples[boundary(start)..<boundary(end)])
        guard let rendered = WAV.checkedResample(slice, from: Double(sampleRate), to: Double(outputRate)) else {
            return WAV.encode([], sampleRate: outputRate)
        }

        // A corrupt clock must not turn a tiny recording into hours of silence.
        // Keep the original clipped copy for takes beyond the studio's 10-minute
        // track limit. The device-rate recording is never trimmed or padded here.
        guard let count = Int(exactly: ((end - start) * Double(outputRate)).rounded()),
              count <= 600 * outputRate else { return WAV.encode(rendered, sampleRate: outputRate) }
        let offset = ((firstSampleTime - start) * Double(outputRate)).rounded()
        let leading = Int(min(Double(count), max(0, offset)))
        let used = min(rendered.count, count - leading)
        if leading == 0, rendered.count == count { return WAV.encode(rendered, sampleRate: outputRate) }
        // Grow the WAV's zero-initialized byte storage directly. Only the real
        // audio goes through the resampler, even if the mic started a second late.
        var data = WAV.header(sampleRate: outputRate, sampleCount: count)
        data.reserveCapacity(WAV.headerBytes + count * 2)
        data.count += leading * 2
        rendered.withUnsafeBytes { data.append(contentsOf: $0.prefix(used * 2)) }
        data.count += (count - leading - used) * 2
        return data
    }
}
