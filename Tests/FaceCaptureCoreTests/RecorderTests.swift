import Foundation
import Testing
import CompanionFormat
import CompanionFixtures
@testable import FaceCaptureCore

func scratchFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("facecore-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Collects everything a source sends and waits for it to end.
final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var storedFrames = [FaceFrame](), storedAudio = [AudioChunk](), finished = false
    let done = DispatchSemaphore(value: 0)
    func take(_ event: FaceSourceEvent) {
        lock.lock(); defer { lock.unlock() }
        switch event {
        case .frame(let frame): storedFrames.append(frame)
        case .audio(let chunk): storedAudio.append(chunk)
        case .ended, .failed: finished = true; done.signal()
        }
    }
    var frames: [FaceFrame] { lock.lock(); defer { lock.unlock() }; return storedFrames }
    var audio: [AudioChunk] { lock.lock(); defer { lock.unlock() }; return storedAudio }
}

func configuration(_ folder: URL, _ source: FaceSource, name: String = "Take") -> TakeRecorder.Configuration {
    TakeRecorder.Configuration(directory: folder, name: name, prompt: SyntheticFaceCapture.prompt, take: 1,
                               app: .init(name: "Face Capture", version: "0.1.0", build: "1"), source: source.info,
                               captureId: SyntheticFaceCapture.captureId)
}

/// Plays a source into a recorder and seals the take.
func record(_ source: FaceSource, into folder: URL, name: String = "Take", sample: (@Sendable () -> Void)? = nil) throws -> TakeRecorder.Result {
    let recorder = try TakeRecorder(configuration(folder, source, name: name))
    let done = DispatchSemaphore(value: 0)
    try source.start { event in
        switch event {
        case .frame(let frame):
            recorder.append(frame)
            sample?()
            // An immediate replay is far faster than a camera. Let the writer keep up.
            if recorder.pendingFrames > 256 { recorder.flush() }
        case .audio(let chunk): recorder.append(chunk)
        case .ended, .failed: done.signal()
        }
    }
    #expect(done.wait(timeout: .now() + 120) == .success)
    return try recorder.finish()
}

@Test func replaySendsEveryFrameAndSampleInOrder() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let source = ReplayFaceSource(capture, pace: .immediate)
    let collector = Collector()
    try source.start(collector.take)
    #expect(collector.done.wait(timeout: .now() + 30) == .success)
    #expect(collector.frames == capture.frames)
    let samples = collector.audio.flatMap(\.samples)
    #expect(samples == (try WAV.decode(try #require(capture.audio))).samples)
    #expect(collector.audio.first?.time == SyntheticFaceCapture.firstTimestamp)
    #expect(source.info.videoFormat.fps == 60)
    #expect(source.info.clockSource == "replay:synthetic")
}

@Test func replayBoundsExtremeAudioOriginsBeforeConvertingToSamples() throws {
    var capture = try SyntheticFaceCapture.make(seconds: 0.25)
    capture.studio.audio?.firstSampleTime = .greatestFiniteMagnitude
    let source = ReplayFaceSource(capture, pace: .immediate)
    let collector = Collector()
    try source.start { collector.take($0) }
    try #require(collector.done.wait(timeout: .now() + 5) == .success)
    #expect(collector.frames == capture.frames && collector.audio.isEmpty)
}

@Test func replayKeepsRecordedTiming() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 0.5, audio: false)
    let source = ReplayFaceSource(capture, pace: .recorded)
    let collector = Collector()
    let start = Date()
    try source.start(collector.take)
    #expect(collector.done.wait(timeout: .now() + 10) == .success)
    let elapsed = Date().timeIntervalSince(start)
    #expect(elapsed > 0.45 && elapsed < 2, "a 0.5 s capture replayed in \(elapsed) s")
    #expect(collector.frames.count == 31)
}

@Test func replayStopsWhenAsked() throws {
    let source = ReplayFaceSource(try SyntheticFaceCapture.make(seconds: 5, audio: false), pace: .recorded)
    let collector = Collector()
    try source.start(collector.take)
    Thread.sleep(forTimeInterval: 0.1)
    source.stop()
    Thread.sleep(forTimeInterval: 0.1)
    let count = collector.frames.count
    Thread.sleep(forTimeInterval: 0.2)
    #expect(collector.frames.count == count && count < 60)
}

@Test func recorderReproducesTheFixtureThroughTheFullWriterPath() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make()
    let result = try record(ReplayFaceSource(capture, pace: .immediate), into: folder)
    #expect(result.frameCount == 601 && result.droppedFrames == 0)
    #expect(result.bundle.lastPathComponent == "Take.facecapture")
    #expect(abs(result.audioSeconds - 10) < 1e-9 && result.audioPath == "replay")
    let read = try FaceCapture.read(result.bundle)
    // Frames, the device-rate audio and the 24 kHz copy are the fixture's own bytes.
    #expect(read.frames == capture.frames)
    #expect(read.audio == capture.audio)
    #expect(read.speech == capture.speech)
    #expect(read.studio.durationSeconds == 10 && read.studio.neutral == .init(start: 0, end: 1.5))
    #expect(read.studio.audio == capture.studio.audio)
    #expect(read.studio.droppedFrames == 0 && read.studio.take == 1)
    #expect(read.manifest.clock == .init(source: "replay:synthetic", unit: "s", audio: "replay"))
    #expect(read.manifest.files.map(\.path) == ["frames.bin", "audio.wav", "speech24k.wav"])
    // Nothing but the sealed bundle is left behind.
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Take.facecapture"])
}

@Test func recorderRetainsAStoppedTakeAcrossAContestedSave() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1)
    let source = ReplayFaceSource(capture, pace: .immediate)
    let setup = configuration(folder, source)
    let recorder = try TakeRecorder(setup)
    let done = DispatchSemaphore(value: 0)
    try source.start { event in
        switch event {
        case .frame(let frame): recorder.append(frame)
        case .audio(let audio): recorder.append(audio)
        case .ended, .failed: done.signal()
        }
    }
    try #require(done.wait(timeout: .now() + 10) == .success)
    _ = try recorder.stop()
    let pending = folder.appendingPathComponent(".recording-" + setup.captureId.uuidString)
    let destination = folder.appendingPathComponent("Take.facecapture")
    let keep = Data("another recording".utf8)
    try keep.write(to: destination)
    #expect(throws: CaptureError.self) { try recorder.seal(words: []) }
    #expect(try Data(contentsOf: destination) == keep)
    try #require(FileManager.default.fileExists(atPath: pending.path))
    let staged = try FaceCapture.read(pending)
    #expect(staged.frames == capture.frames && staged.audio == capture.audio)
    #expect(staged.speech == capture.speech && staged.words == [])
    try FileManager.default.removeItem(at: destination)
    let result = try recorder.seal()
    #expect(try FaceCapture.read(result.bundle) == staged)
    #expect(throws: CaptureError.self) { try recorder.seal() }
    #expect(try FaceCapture.read(result.bundle) == staged)
}

@Test func recorderCheckpointsFramesBeforeRecognition() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    let setup = configuration(folder, ReplayFaceSource(capture))
    let recorder = try TakeRecorder(setup)
    capture.frames.forEach { recorder.append($0) }
    _ = try recorder.stop()
    let pending = folder.appendingPathComponent(".recording-" + setup.captureId.uuidString)
    #expect(try FaceCapture.read(pending).frames == capture.frames)
    recorder.cancel()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}

@Test func recorderWritesWordsAndWorksWithoutAudio() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = ReplayFaceSource(try SyntheticFaceCapture.make(seconds: 1, audio: false), pace: .immediate)
    let recorder = try TakeRecorder(configuration(folder, source))
    let done = DispatchSemaphore(value: 0)
    try source.start { event in
        if case .frame(let frame) = event { recorder.append(frame) } else { done.signal() }
    }
    #expect(done.wait(timeout: .now() + 30) == .success)
    let result = try recorder.finish(words: [])
    let read = try FaceCapture.read(result.bundle)
    #expect(read.audio == nil && read.speech == nil && read.studio.audio == nil && read.manifest.clock.audio == nil)
    #expect(read.words == [])
    #expect(try Data(contentsOf: result.bundle.appendingPathComponent("words.json")) == Data("[\n\n]\n".utf8))
}

@Test func recorderDropsAndCountsWhenTheRingIsFull() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    var setup = configuration(folder, ReplayFaceSource(capture))
    setup.ringCapacity = 16
    let recorder = try TakeRecorder(setup)
    recorder.holdWriter = true
    for frame in capture.frames.prefix(20) { recorder.append(frame) }
    #expect(recorder.droppedFrames == 4)
    let result = try recorder.finish()
    #expect(result.frameCount == 16 && result.droppedFrames == 4)
    #expect(try FaceCapture.read(result.bundle).studio.droppedFrames == 4)
}

@Test func recorderRepairsBadFramesAndRefusesAnEmptyTake() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    var frames = Array(capture.frames.prefix(4))
    frames[1].values[24] = 1.3
    frames[2].values[60] = .nan
    frames[3].timestamp = frames[0].timestamp
    for frame in frames { recorder.append(frame) }
    let read = try FaceCapture.read(try recorder.finish().bundle)
    #expect(read.frames.count == 3 && read.studio.droppedFrames == 1)
    #expect(read.frames[1].values[24] == 1)
    #expect(!read.frames[2].isTracked && read.frames[2].values == read.frames[1].values)
    let empty = try TakeRecorder(configuration(folder, ReplayFaceSource(capture), name: "Empty"))
    #expect(throws: CaptureError.self) { try empty.finish() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Take.facecapture"])
    let cancelled = try TakeRecorder(configuration(folder, ReplayFaceSource(capture), name: "Cancelled"))
    cancelled.append(capture.frames[0])
    cancelled.cancel()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Take.facecapture"])
}

@Test func recorderFillsAudioHolesWithSilence() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    for frame in capture.frames { recorder.append(frame) }
    let start = SyntheticFaceCapture.firstTimestamp
    recorder.append(AudioChunk(time: start, sampleRate: 48_000, samples: [Int16](repeating: 100, count: 4800), path: "test"))
    // 0.1 s is missing here, and the next chunk overlaps the one after it by 10 ms.
    recorder.append(AudioChunk(time: start + 0.2, sampleRate: 48_000, samples: [Int16](repeating: 200, count: 4800), path: "test"))
    recorder.append(AudioChunk(time: start + 0.29, sampleRate: 48_000, samples: [Int16](repeating: 300, count: 4800), path: "test"))
    let read = try FaceCapture.read(try recorder.finish().bundle)
    let wave = try WAV.decode(try #require(read.audio))
    #expect(wave.samples.count == 4800 * 4 - 480)
    #expect(wave.samples[4799] == 100 && wave.samples[4800] == 0 && wave.samples[9599] == 0 && wave.samples[9600] == 200)
    #expect(wave.samples[14_400] == 300)
}

@Test(arguments: [44_100, 48_000])
func recorderPlacesShortMicrophoneCallbacksOnTheFaceClock(rate: Int) throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 0.25, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    capture.frames.forEach { recorder.append($0) }
    let start = SyntheticFaceCapture.firstTimestamp + 0.025
    func send(_ position: Double, _ samples: [Int16]) {
        recorder.append(AudioChunk(time: start + position / Double(rate), sampleRate: rate,
                                   samples: samples, path: "mic"))
    }
    let first = [Int16](repeating: 1_000, count: 128)
    let second = [Int16](repeating: 2_000, count: 128)
    let overlap = (0..<128).map { Int16(3_000 + $0) }
    let tail = [Int16](repeating: 4_000, count: 63)
    send(0, first)
    send(0, first) // Duplicate callback. Samples 128..<256 are still missing.
    send(256, second)
    send(320, overlap) // Only the final 64 samples are new.
    send(449, tail) // One missing sample at 448.
    send(512.24, first) // Sub-sample clock noise should not insert silence.

    let saved = try recorder.finish()
    let read = try FaceCapture.read(saved.bundle)
    var expected = first
    expected += [Int16](repeating: 0, count: 128)
    expected += second
    expected += overlap.suffix(64)
    expected.append(0)
    expected += tail
    expected += first
    #expect(saved.audioSeconds == Double(expected.count) / Double(rate))
    #expect(read.studio.audio?.firstSampleTime == start)
    #expect(read.audio == WAV.encode(expected, sampleRate: rate))

    // The studio reads the speech copy from the first face timestamp. The
    // microphone started 25 ms (600 speech samples) later.
    var speech = [Int16](repeating: 0, count: 600)
    speech += WAV.resample(expected, from: Double(rate), to: 24_000)
    speech += [Int16](repeating: 0, count: 6_000 - speech.count)
    #expect(read.speech == WAV.encode(speech, sampleRate: 24_000))
}

@Test func recorderKeepsASignalAfterATwelveSecondInterruptionOnTime() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 13, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    for frame in capture.frames { recorder.append(frame) }
    let start = SyntheticFaceCapture.firstTimestamp
    recorder.append(AudioChunk(time: start, sampleRate: 48_000, samples: [Int16](repeating: 2_000, count: 4_800), path: "mic"))
    recorder.append(AudioChunk(time: start + 12.1, sampleRate: 48_000, samples: [Int16](repeating: 8_000, count: 4_800), path: "mic"))
    let saved = try FaceCapture.read(try recorder.finish().bundle)
    let raw = try WAV.decode(try #require(saved.audio))
    try #require(raw.samples.count == 585_600)
    #expect(raw.samples[4_800..<580_800].allSatisfy { $0 == 0 })
    #expect(raw.samples[580_800] == 8_000 && raw.samples.last == 8_000)
    let voice = try WAV.decode(try #require(saved.speech))
    try #require(voice.samples.count == 312_000)
    #expect(voice.samples[243_600] == 0) // 10.15 s, where the old ten-second cap put the signal.
    #expect(voice.samples[291_600] > 7_990) // 12.15 s, halfway through the real signal.
    #expect(voice.samples.suffix(19_200).allSatisfy { $0 == 0 })
}

@Test func recorderRejectsInvalidClockJumpsWithoutMovingSubsequentAudio() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 0.25, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    for frame in capture.frames { recorder.append(frame) }
    let start = SyntheticFaceCapture.firstTimestamp
    func send(_ time: Double, _ value: Int16, rate: Int = 48_000) {
        recorder.append(AudioChunk(time: time, sampleRate: rate, samples: [Int16](repeating: value, count: 4_800), path: "mic"))
    }
    send(start, -1, rate: .max)
    send(.greatestFiniteMagnitude, -1)
    send(start, 1_000)
    send(start + 601, -1)
    send(start - 601, -1)
    send(-Double.greatestFiniteMagnitude, -1)
    send(start + 0.1, 2_000)
    let saved = try FaceCapture.read(try recorder.finish().bundle)
    let raw = try WAV.decode(try #require(saved.audio))
    #expect(saved.studio.audio?.firstSampleTime == start && raw.samples.count == 9_600)
    #expect(raw.samples.prefix(4_800).allSatisfy { $0 == 1_000 })
    #expect(raw.samples.suffix(4_800).allSatisfy { $0 == 2_000 })
}

private func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

private final class Peak: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0, calls = 0
    func sample() {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        if calls % 256 == 0 { value = max(value, footprint()) }
    }
    func final() -> Int { lock.lock(); defer { lock.unlock() }; value = max(value, footprint()); return value }
}

@Test func fiveMinuteReplayStaysUnder150MB() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The 10 s fixture 30 times over: 300 s, 18,030 frames and 28.8 MB of audio.
    let source = ReplayFaceSource(try SyntheticFaceCapture.make(), pace: .immediate, loops: 30)
    let peak = Peak()
    let result = try record(source, into: folder, name: "Long") { peak.sample() }
    let megabytes = Double(peak.final()) / 1_048_576
    #expect(result.frameCount == 601 * 30 && result.droppedFrames == 0)
    #expect(result.durationSeconds > 300 && result.durationSeconds < 301)
    #expect(megabytes < 150, "peak footprint of the whole test process was \(megabytes) MB")
    print("fiveMinuteReplay: \(result.frameCount) frames, \(result.audioSeconds) s audio, peak process footprint \(String(format: "%.1f", megabytes)) MB")
    let manifest = try CaptureBundle.manifest(at: result.bundle, format: FaceCapture.format, maximumVersion: 1)
    try CaptureBundle.verifyFiles(of: manifest, at: result.bundle)
    #expect(manifest.files.first { $0.path == "frames.bin" }?.bytes == 16 + 18_030 * 424)
}

@Test func failedSpeechCopyKeepsFinalizedFramesAndAudio() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1)
    let setup = configuration(folder, ReplayFaceSource(capture))
    let recorder = try TakeRecorder(setup)
    let wave = try WAV.decode(try #require(capture.audio))
    recorder.append(AudioChunk(time: capture.frames[0].timestamp, sampleRate: wave.sampleRate,
                               samples: wave.samples, path: "manual"))
    capture.frames.forEach { recorder.append($0) }
    let work = folder.appendingPathComponent(".recording-" + setup.captureId.uuidString)
    let speech = work.appendingPathComponent(FaceCapture.speechFile)
    let other = Data("occupied".utf8)
    try other.write(to: speech)
    #expect(throws: CaptureError.self) { try recorder.stop() }
    #expect(try Data(contentsOf: speech) == other)
    let library = TakeLibrary(directory: folder)
    let stopped = try #require(library.interruptedTakes().first)
    #expect(throws: CaptureError.self) { try library.recover(stopped) }
    try FileManager.default.removeItem(at: speech)
    let saved = try FaceCapture.read(library.recover(stopped).url)
    #expect(saved.frames == capture.frames && saved.audio == capture.audio && saved.speech == nil)
}

@Test func optionalFileBudgetIncludesFinalManifestWithoutAllocatingThePayload() throws {
    var draft = try SyntheticFaceCapture.make(seconds: 1, audio: false).manifest
    draft.files = draft.files.filter { $0.path == FaceCapture.framesFile }
    try #require(draft.files.count == 1)
    draft.files[0].bytes = CaptureBundle.maximumBytes - 32_768
    let speech = CaptureManifest.File(path: FaceCapture.speechFile, role: FaceCapture.Role.speech,
                                     bytes: 32_768, sha256: CaptureBundle.sha256(Data()))
    _ = try TakeRecorder.checkpointBytes(draft, pending: nil)
    #expect(throws: CaptureError.self) { try TakeRecorder.checkpointBytes(draft, pending: speech) }
    draft.files[0].bytes -= 32_768
    _ = try TakeRecorder.checkpointBytes(draft, pending: speech)
}

@Test func interruptedWordSaveRequiresTheExpectedBytes() throws {
    for installed in [false, true] {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
        let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
        capture.frames.forEach { recorder.append($0) }
        _ = try recorder.stop()
        let library = TakeLibrary(directory: folder)
        let work = try #require(library.interruptedTakes().first?.url)
        let words = try CaptureJSON.encode([WordTiming]())
        let pending = CaptureManifest.File(path: FaceCapture.wordsFile, role: FaceCapture.Role.words,
                                           bytes: words.count, sha256: CaptureBundle.sha256(words))
        var draft = try FaceCapture.read(work).manifest
        draft.unknown[TakeRecorder.pendingFileKey] = try JSONValue.wrap(pending)
        try CaptureJSON.encode(draft).write(to: work.appendingPathComponent(CaptureBundle.manifestName), options: .atomic)
        let stopped = try #require(library.interruptedTakes().first)
        if installed {
            let url = work.appendingPathComponent(FaceCapture.wordsFile)
            let wrong = Data(repeating: 0, count: words.count)
            try wrong.write(to: url)
            #expect(throws: CaptureError.self) { try library.recover(stopped) }
            #expect(library.interruptedTakes() == [stopped])
            #expect(try Data(contentsOf: url) == wrong)
            try words.write(to: url)
        }
        let saved = try FaceCapture.read(library.recover(stopped).url)
        #expect(saved.frames == capture.frames)
        #expect(saved.words == (installed ? [] : nil))
        #expect(saved.manifest.unknown[TakeRecorder.pendingFileKey] == nil)
    }
}
