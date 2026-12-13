import Foundation
import CompanionFormat

/// Writes one take to disk as it is captured, then seals it as a `.facecapture` bundle.
///
/// `append` never waits for the disk: frames go into a fixed ring and a background queue
/// writes them. When the ring is full the frame is dropped and counted.
public final class TakeRecorder: @unchecked Sendable {
    public struct Configuration: Sendable {
        /// Folder that receives `<name>.facecapture`.
        public var directory: URL
        public var name: String
        public var prompt: FaceCaptureStudio.Prompt
        public var take: Int?
        public var app: CaptureManifest.App
        public var source: FaceSourceInfo
        public var neutralSeconds: Double
        public var notes: String?
        public var captureId: UUID
        public var createdAt: Date
        public var ringCapacity: Int

        public init(directory: URL, name: String, prompt: FaceCaptureStudio.Prompt, take: Int? = nil,
                    app: CaptureManifest.App, source: FaceSourceInfo, neutralSeconds: Double = 1.5,
                    notes: String? = nil, captureId: UUID = UUID(), createdAt: Date = Date(), ringCapacity: Int = 1024) {
            self.directory = directory; self.name = name; self.prompt = prompt; self.take = take; self.app = app
            self.source = source; self.neutralSeconds = neutralSeconds; self.notes = notes
            self.captureId = captureId; self.createdAt = createdAt; self.ringCapacity = max(8, ringCapacity)
        }
    }

    public struct Result: Sendable {
        public let bundle: URL
        public let frameCount: Int
        public let droppedFrames: Int
        public let durationSeconds: Double
        public let audioSeconds: Double
        public let audioPath: String?
    }

    private let configuration: Configuration
    private let work: URL
    private let queue = DispatchQueue(label: "TakeRecorder.writer", qos: .utility)
    private let lock = NSLock()

    // Guarded by `lock`: the ring and the counters `append` touches.
    private var ring: [FaceFrame?]
    private var head = 0, pending = 0
    private var dropped = 0
    private var draining = false
    private var closed = false
    private var lastAccepted = -Double.infinity
    private var lastGood: [Float]?

    // Touched only on `queue`.
    private var frames: FaceFrameWriter?
    private var audio: FileHandle?
    private var audioSamples = 0
    private var audioRate = 0
    private var audioFirst = 0.0
    private var audioPath: String?
    private var firstTime: Double?, lastTime = 0.0
    private var failure: Error?
    /// While true, a full ring holds frames instead of dropping them. For tests only.
    var holdWriter = false

    public init(_ configuration: Configuration) throws {
        self.configuration = configuration
        ring = [FaceFrame?](repeating: nil, count: configuration.ringCapacity)
        let manager = FileManager.default
        try manager.createDirectory(at: configuration.directory, withIntermediateDirectories: true)
        work = configuration.directory.appendingPathComponent(".recording-" + configuration.captureId.uuidString)
        try manager.createDirectory(at: work, withIntermediateDirectories: false)
        Self.protect(work)
        frames = try FaceFrameWriter(url: work.appendingPathComponent(FaceCapture.framesFile))
        Self.protect(work.appendingPathComponent(FaceCapture.framesFile))
    }

    /// Face and voice recordings are personal data: on a phone they are readable only while it is unlocked.
    static func protect(_ url: URL) {
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        #endif
    }

    public var droppedFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return dropped
    }

    /// Frames waiting in the ring for the writer.
    public var pendingFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    /// Takes one frame. Safe to call from a sensor callback: it only copies into the ring.
    public func append(_ frame: FaceFrame) {
        var frame = frame
        lock.lock()
        guard !closed else { lock.unlock(); return }
        // A file with a bad value is rejected whole, so a bad frame is repaired here and flagged untracked.
        if frame.values.allSatisfy(\.isFinite) {
            for slot in 0..<FaceFrame.coefficientCount { frame.values[slot] = min(1, max(0, frame.values[slot])) }
            lastGood = frame.values
        } else {
            frame.values = lastGood ?? Self.rest
            frame.flags &= ~FaceFrame.trackedFlag
        }
        guard frame.timestamp.isFinite, frame.timestamp > lastAccepted, pending < ring.count else {
            dropped += 1
            lock.unlock()
            return
        }
        lastAccepted = frame.timestamp
        ring[(head + pending) % ring.count] = frame
        pending += 1
        let schedule = !draining && !holdWriter
        if schedule { draining = true }
        lock.unlock()
        if schedule { queue.async { [self] in drain() } }
    }

    private static let rest: [Float] = {
        var values = [Float](repeating: 0, count: FaceFrame.floatCount)
        for matrix in [52, 68, 84] { for diagonal in [0, 5, 10, 15] { values[matrix + diagonal] = 1 } }
        values[102] = 1
        return values
    }()

    private func drain() {
        while true {
            lock.lock()
            guard pending > 0 else { draining = false; lock.unlock(); return }
            var batch = [FaceFrame]()
            batch.reserveCapacity(pending)
            while pending > 0 {
                if let frame = ring[head] { batch.append(frame) }
                ring[head] = nil
                head = (head + 1) % ring.count
                pending -= 1
            }
            lock.unlock()
            guard failure == nil, let first = batch.first, let last = batch.last else { continue }
            if firstTime == nil { firstTime = first.timestamp }
            lastTime = last.timestamp
            do { try frames?.append(batch) } catch { failure = error }
        }
    }

    /// Takes audio. The samples are copied to the writer queue and appended to `audio.wav`.
    public func append(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0, chunk.time.isFinite else { return }
        lock.lock()
        let open = !closed
        lock.unlock()
        guard open else { return }
        queue.async { [self] in write(chunk) }
    }

    private func write(_ chunk: AudioChunk) {
        guard failure == nil else { return }
        do {
            if audio == nil {
                let url = work.appendingPathComponent(FaceCapture.audioFile)
                guard FileManager.default.createFile(atPath: url.path,
                                                     contents: WAV.header(sampleRate: chunk.sampleRate, sampleCount: 0)) else {
                    throw CaptureError("Could not create audio.wav.")
                }
                Self.protect(url)
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                audio = handle
                audioRate = chunk.sampleRate
                audioFirst = chunk.time
                audioPath = chunk.path
            }
            guard chunk.sampleRate == audioRate, let audio else { return }
            var samples = chunk.samples
            // Keep the file on the capture clock: fill a hole with silence, cut an overlap.
            let expected = audioFirst + Double(audioSamples) / Double(audioRate)
            let offset = Int(((chunk.time - expected) * Double(audioRate)).rounded())
            let tolerance = audioRate / 200
            if offset > tolerance {
                let silence = [Int16](repeating: 0, count: min(offset, audioRate * 10))
                try silence.withUnsafeBytes { try audio.write(contentsOf: Data($0)) }
                audioSamples += silence.count
            } else if offset < -tolerance {
                samples.removeFirst(min(samples.count, -offset))
            }
            guard !samples.isEmpty else { return }
            try samples.withUnsafeBytes { try audio.write(contentsOf: Data($0)) }
            audioSamples += samples.count
        } catch { failure = error }
    }

    /// Waits until everything appended so far is on disk. A replay that runs faster than
    /// real time calls this so it cannot outrun the writer. A live source never needs it.
    public func flush() {
        queue.sync { drain() }
    }

    /// Stops and deletes everything written so far.
    public func cancel() {
        lock.lock(); closed = true; lock.unlock()
        queue.sync { discard() }
    }

    /// Stops the take and writes its frames and audio, without sealing it. The 24 kHz speech
    /// copy is then on disk for word recognition. Returns its URL, or nil for a take without audio.
    public func stop() throws -> URL? {
        lock.lock()
        guard !closed else { lock.unlock(); throw CaptureError("This take is already finished.") }
        closed = true
        holdWriter = false
        lock.unlock()
        return try queue.sync {
            do { return try settle() }
            catch { discard(); throw error }
        }
    }

    /// Seals a stopped take as a bundle. `words` becomes `words.json` when given.
    public func seal(words: [WordTiming]? = nil) throws -> Result {
        try queue.sync {
            do { return try bundle(words) }
            catch { discard(); throw error }
        }
    }

    /// Stops and seals in one step.
    public func finish(words: [WordTiming]? = nil) throws -> Result {
        _ = try stop()
        return try seal(words: words)
    }

    private var entries = [CaptureManifest.File]()
    private var audioInfo: FaceCaptureStudio.Audio?
    private var settled = false
    private var frameCount = 0

    private func discard() {
        try? frames?.finish()
        try? audio?.close()
        frames = nil; audio = nil
        try? FileManager.default.removeItem(at: work)
    }

    private func entry(_ name: String, _ role: String) throws {
        let url = work.appendingPathComponent(name)
        Self.protect(url)
        let digest = try CaptureBundle.sha256(file: url)
        entries.append(.init(path: name, role: role, bytes: digest.bytes, sha256: digest.sha256))
    }

    private func settle() throws -> URL? {
        drain()
        if let failure { throw failure }
        guard let frames, let firstTime, frames.count > 0 else {
            throw CaptureError("The take has no frames. Nothing was saved.")
        }
        try frames.finish()
        frameCount = frames.count
        self.frames = nil
        try entry(FaceCapture.framesFile, FaceCapture.Role.frames)
        var speechURL: URL?
        if let audio, audioSamples > 0 {
            try audio.seek(toOffset: 0)
            try audio.write(contentsOf: WAV.header(sampleRate: audioRate, sampleCount: audioSamples))
            try audio.synchronize()
            try audio.close()
            self.audio = nil
            audioInfo = .init(sampleRate: audioRate, channels: 1, firstSampleTime: audioFirst)
            try entry(FaceCapture.audioFile, FaceCapture.Role.audio)
            // The device-rate file is mapped, not read, so a long take stays small in memory.
            let mapped = try Data(contentsOf: work.appendingPathComponent(FaceCapture.audioFile), options: .alwaysMapped)
            let speech = mapped.withUnsafeBytes { bytes -> Data in
                let samples = UnsafeRawBufferPointer(rebasing: bytes[WAV.headerBytes...]).bindMemory(to: Int16.self)
                return FaceCapture.speechCopy(of: samples, sampleRate: audioRate, firstSampleTime: audioFirst,
                                              from: firstTime, to: lastTime)
            }
            let url = work.appendingPathComponent(FaceCapture.speechFile)
            try speech.write(to: url)
            try entry(FaceCapture.speechFile, FaceCapture.Role.speech)
            speechURL = url
        } else {
            try? audio?.close()
            self.audio = nil
            try? FileManager.default.removeItem(at: work.appendingPathComponent(FaceCapture.audioFile))
        }
        settled = true
        return speechURL
    }

    private func bundle(_ words: [WordTiming]?) throws -> Result {
        guard settled, let firstTime else { throw CaptureError("Stop the take before sealing it.") }
        settled = false
        let manager = FileManager.default
        if let words {
            try CaptureJSON.encode(words).write(to: work.appendingPathComponent(FaceCapture.wordsFile))
            try entry(FaceCapture.wordsFile, FaceCapture.Role.words)
        }
        let duration = lastTime - firstTime
        let studio = FaceCaptureStudio(
            prompt: configuration.prompt, frameCount: frameCount, durationSeconds: duration,
            neutral: .init(start: 0, end: min(configuration.neutralSeconds, duration)),
            videoFormat: configuration.source.videoFormat, audio: audioInfo, take: configuration.take,
            droppedFrames: droppedFrames)
        let manifest = CaptureManifest(
            format: FaceCapture.format, formatVersion: FaceCapture.formatVersion,
            captureId: configuration.captureId.uuidString,
            createdAt: CaptureBundle.timestamp(configuration.createdAt), app: configuration.app,
            device: configuration.source.device,
            clock: .init(source: configuration.source.clockSource, unit: "s", audio: audioInfo == nil ? nil : audioPath),
            files: entries, notes: configuration.notes, studio: try JSONValue.wrap(studio))
        let manifestURL = work.appendingPathComponent(CaptureBundle.manifestName)
        try CaptureJSON.encode(manifest).write(to: manifestURL)
        Self.protect(manifestURL)
        let bundle = configuration.directory.appendingPathComponent(configuration.name)
            .appendingPathExtension(FaceCapture.fileExtension)
        guard !manager.fileExists(atPath: bundle.path) else {
            throw CaptureError("\(bundle.lastPathComponent) already exists.")
        }
        try manager.moveItem(at: work, to: bundle)
        return Result(bundle: bundle, frameCount: frameCount, droppedFrames: droppedFrames,
                      durationSeconds: duration, audioSeconds: audioInfo == nil ? 0 : Double(audioSamples) / Double(audioRate),
                      audioPath: audioInfo == nil ? nil : audioPath)
    }
}
