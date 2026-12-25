import Foundation
import Darwin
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
    private let directoryHandle: FileHandle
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
        guard !configuration.name.isEmpty, !configuration.name.hasPrefix("."),
              !configuration.name.contains("/"), !configuration.name.contains("\0") else {
            throw CaptureError("Choose a file name for this take.")
        }
        self.configuration = configuration
        ring = [FaceFrame?](repeating: nil, count: configuration.ringCapacity)
        let manager = FileManager.default
        try manager.createDirectory(at: configuration.directory, withIntermediateDirectories: true)
        work = configuration.directory.appendingPathComponent(".recording-" + configuration.captureId.uuidString)
        try manager.createDirectory(at: work, withIntermediateDirectories: false)
        Self.protect(work)
        // Keep the directory alive even if recovery moves it. A later folder
        // occupying the same path must never be cancelled by this recorder.
        let fd = open(work.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CaptureError("The recording folder could not be opened.") }
        directoryHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { frames = try FaceFrameWriter(url: work.appendingPathComponent(FaceCapture.framesFile)) }
        catch {
            try? manager.removeItem(at: work)
            throw error
        }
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
        guard frame.timestamp.isFinite, frame.timestamp > lastAccepted, pending < ring.count else {
            dropped += 1
            lock.unlock()
            return
        }
        // Never use a dropped or incomplete row to repair the next frame.
        if frame.values.count == FaceFrame.floatCount, frame.values.allSatisfy(\.isFinite) {
            for slot in 0..<FaceFrame.coefficientCount { frame.values[slot] = min(1, max(0, frame.values[slot])) }
            lastGood = frame.values
        } else {
            frame.values = lastGood ?? Self.rest
            frame.flags &= ~FaceFrame.trackedFlag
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
        guard !chunk.samples.isEmpty, WAV.sampleRates.contains(chunk.sampleRate),
              Int(exactly: (chunk.time * Double(chunk.sampleRate)).rounded()) != nil else { return }
        // Enqueue before releasing the lock so stop cannot overtake accepted audio.
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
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
            // Bound a single clock discontinuity, not the cumulative take length.
            // A bad callback cannot shift later audio or consume the whole disk.
            guard let offset = Int(exactly: ((chunk.time - expected) * Double(audioRate)).rounded()),
                  offset <= audioRate * 600 else { return }
            let tolerance = audioRate / 200
            if offset < -tolerance {
                guard offset > -samples.count else { return }
                samples.removeFirst(-offset)
            }
            var missing = offset > tolerance ? offset : 0
            let remaining = (CaptureBundle.maximumBytes - WAV.headerBytes) / 2 - audioSamples
            guard missing <= remaining - samples.count else { return }
            if missing > 0 {
                let block = Data(count: min(missing, 32_768) * 2)
                while missing > 0 {
                    let count = min(missing, block.count / 2)
                    try audio.write(contentsOf: block.prefix(count * 2))
                    audioSamples += count
                    missing -= count
                }
            }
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

    /// Finalizes the media and checkpoints a readable take before word recognition.
    /// Returns the 24 kHz speech copy URL, or nil for a take without audio.
    public func stop() throws -> URL? {
        lock.lock()
        guard !closed else { lock.unlock(); throw CaptureError("This take is already finished.") }
        closed = true
        holdWriter = false
        lock.unlock()
        return try queue.sync {
            do { try settle() }
            catch { discard(); throw error }
            // A full disk while deriving optional data must not destroy the
            // only copy of the finalized frames and device-rate audio.
            try writeCheckpoint()
            return try prepareSpeech()
        }
    }

    /// Seals a stopped take. Publication failures leave the protected checkpoint
    /// available for another seal attempt or recovery in the Library after relaunch.
    public func seal(words: [WordTiming]? = nil) throws -> Result {
        try queue.sync { try bundle(words) }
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
    private var ownsWork = true
    private var checkpoint: Data?
    private var attemptedPublication = false

    private var stillOwnsDirectory: Bool {
        var original = stat(), current = stat()
        return ownsWork && fstat(directoryHandle.fileDescriptor, &original) == 0
            && lstat(work.path, &current) == 0
            && original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }

    private func discard() {
        guard ownsWork else { return }
        defer { ownsWork = false }
        settled = false
        try? frames?.finish()
        try? audio?.close()
        frames = nil; audio = nil
        if stillOwnsDirectory { try? FileManager.default.removeItem(at: work) }
    }

    private func entry(_ name: String, _ role: String) throws {
        let url = work.appendingPathComponent(name)
        Self.protect(url)
        let digest = try CaptureBundle.sha256(file: url)
        entries.append(.init(path: name, role: role, bytes: digest.bytes, sha256: digest.sha256))
    }

    private func settle() throws {
        guard stillOwnsDirectory else { throw CaptureError("The recording folder changed.") }
        drain()
        if let failure { throw failure }
        guard let frames, firstTime != nil, frames.count > 0 else {
            throw CaptureError("The take has no frames. Nothing was saved.")
        }
        try frames.finish()
        frameCount = frames.count
        self.frames = nil
        try entry(FaceCapture.framesFile, FaceCapture.Role.frames)
        if let audio, audioSamples > 0 {
            try audio.seek(toOffset: 0)
            try audio.write(contentsOf: WAV.header(sampleRate: audioRate, sampleCount: audioSamples))
            try audio.synchronize()
            try audio.close()
            self.audio = nil
            audioInfo = .init(sampleRate: audioRate, channels: 1, firstSampleTime: audioFirst)
            try entry(FaceCapture.audioFile, FaceCapture.Role.audio)
        } else {
            try? audio?.close()
            self.audio = nil
            try? FileManager.default.removeItem(at: work.appendingPathComponent(FaceCapture.audioFile))
        }
        settled = true
    }

    private func prepareSpeech() throws -> URL? {
        guard audioInfo != nil, let firstTime else { return nil }
        let mapped = try Data(contentsOf: work.appendingPathComponent(FaceCapture.audioFile), options: .alwaysMapped)
        guard mapped.count >= WAV.headerBytes else { throw CaptureError("The recording audio is incomplete.") }
        let speech = mapped.withUnsafeBytes { bytes -> Data in
            let samples = UnsafeRawBufferPointer(rebasing: bytes[WAV.headerBytes...]).bindMemory(to: Int16.self)
            return FaceCapture.speechCopy(of: samples, sampleRate: audioRate, firstSampleTime: audioFirst,
                                          from: firstTime, to: lastTime)
        }
        try saveDerived(speech, name: FaceCapture.speechFile, role: FaceCapture.Role.speech)
        return work.appendingPathComponent(FaceCapture.speechFile)
    }

    // Store the expected digest first. After either atomic write an interrupted
    // save can distinguish a complete derivative from an unrelated extra file.
    static let pendingFileKey = "pendingFaceCaptureFile"

    private func saveDerived(_ bytes: Data, name: String, role: String) throws {
        guard stillOwnsDirectory, try CaptureBundle.manifestData(at: work) == checkpoint,
              try !FileManager.default.contentsOfDirectory(atPath: work.path).contains(name) else {
            throw CaptureError("The recording changed. Check the Library before saving.")
        }
        let file = CaptureManifest.File(path: name, role: role, bytes: bytes.count, sha256: CaptureBundle.sha256(bytes))
        try writeCheckpoint(pending: file)
        let url = work.appendingPathComponent(name)
        try bytes.write(to: url, options: .atomic)
        Self.protect(url)
        entries.append(file)
        try writeCheckpoint()
    }

    private func writeCheckpoint(pending: CaptureManifest.File? = nil) throws {
        guard let firstTime else { throw CaptureError("There are no frames to save.") }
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
        let data = try Self.checkpointBytes(manifest, pending: pending)
        try data.write(to: manifestURL, options: .atomic)
        Self.protect(manifestURL)
        checkpoint = data
    }

    /// The temporary journal and the final manifest must each fit the format.
    /// Otherwise leave the earlier, readable recording intact.
    static func checkpointBytes(_ manifest: CaptureManifest, pending: CaptureManifest.File?) throws -> Data {
        func checked(_ value: CaptureManifest) throws -> Data {
            let data = try CaptureJSON.encode(value)
            _ = try CaptureBundle.manifest(data, format: FaceCapture.format, maximumVersion: FaceCapture.formatVersion)
            return data
        }
        guard let pending else { return try checked(manifest) }
        var final = manifest
        final.files.append(pending)
        _ = try checked(final)
        var draft = manifest
        draft.unknown[pendingFileKey] = try JSONValue.wrap(pending)
        return try checked(draft)
    }

    private func bundle(_ words: [WordTiming]?) throws -> Result {
        guard settled, stillOwnsDirectory, let firstTime else { throw CaptureError("The stopped take is no longer available.") }
        if checkpoint == nil { try writeCheckpoint() }
        guard try CaptureBundle.manifestData(at: work) == checkpoint else {
            throw CaptureError("The stopped recording changed. Check the Library before saving.")
        }
        // Recognition can take time. Verify the exact files before sharing,
        // even on the first attempt. The writer already checked the frame stream.
        _ = try TakeLibrary.validateCheckpoint(at: work, id: configuration.captureId, recovering: false)
        if !attemptedPublication, let words {
            try saveDerived(CaptureJSON.encode(words), name: FaceCapture.wordsFile, role: FaceCapture.Role.words)
        }
        attemptedPublication = true
        let bundle = configuration.directory.appendingPathComponent(configuration.name)
            .appendingPathExtension(FaceCapture.fileExtension)
        guard stillOwnsDirectory else { throw CaptureError("The recording folder changed.") }
        try Self.publish(work, to: bundle)
        ownsWork = false
        settled = false
        let duration = lastTime - firstTime
        return Result(bundle: bundle, frameCount: frameCount, droppedFrames: droppedFrames,
                      durationSeconds: duration, audioSeconds: audioInfo == nil ? 0 : Double(audioSamples) / Double(audioRate),
                      audioPath: audioInfo == nil ? nil : audioPath)
    }

    static func publish(_ folder: URL, to destination: URL) throws {
        guard renamex_np(folder.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let issue = errno == EEXIST ? "That file name is taken." : "The recording could not be moved."
            throw CaptureError("\(issue) Open Library to recover the take.")
        }
    }
}
