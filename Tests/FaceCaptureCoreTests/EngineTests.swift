import Foundation
import Testing
import CompanionFormat
import CompanionFixtures
@testable import FaceCaptureCore

/// A source the test drives by hand.
final class ManualSource: FaceSource, @unchecked Sendable {
    let info = FaceSourceInfo(videoFormat: .init(fps: 60, width: 1280, height: 720), clockSource: "manual",
                              device: .init(model: "test", systemVersion: "27.0", capabilities: ["truedepth"]))
    private let lock = NSLock()
    private var handler: (@Sendable (FaceSourceEvent) -> Void)?
    private var fallbacks = 0
    var hasFallback = true
    func start(_ handler: @escaping @Sendable (FaceSourceEvent) -> Void) throws {
        lock.lock(); self.handler = handler; lock.unlock()
    }
    func stop() { lock.lock(); handler = nil; lock.unlock() }
    func send(_ event: FaceSourceEvent) {
        lock.lock(); let handler = handler; lock.unlock()
        handler?(event)
    }
    func useAudioFallback() -> Bool {
        lock.lock(); defer { lock.unlock() }
        fallbacks += 1
        return hasFallback
    }
    var fallbackRequests: Int { lock.lock(); defer { lock.unlock() }; return fallbacks }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

@Test func engineRecordsATakeWithNeutralThenReading() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 3)
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    let beeps = Counter()
    engine.onReadingStarted { beeps.add() }
    #expect(throws: CaptureError.self) { try engine.beginTake(configuration(folder, source)) }
    try engine.start()
    source.send(.frame(capture.frames[0]))
    #expect(engine.snapshot.phase == .idle && engine.snapshot.quality == .good && !engine.isRecording)
    try engine.beginTake(configuration(folder, source))
    #expect(throws: CaptureError.self) { try engine.beginTake(configuration(folder, source, name: "Second")) }
    #expect(engine.snapshot.phase == .neutral(remaining: 1.5))
    let wave = try WAV.decode(try #require(capture.audio))
    for (index, frame) in capture.frames.enumerated() {
        source.send(.audio(AudioChunk(time: frame.timestamp, sampleRate: 48_000,
                                      samples: Array(wave.samples[(index*800)..<min(wave.samples.count, index*800+800)]), path: "manual")))
        source.send(.frame(frame))
        if index == 45 {
            guard case .neutral(let remaining) = engine.snapshot.phase else { Issue.record("expected the neutral phase"); return }
            #expect(abs(remaining - 0.75) < 1e-9 && beeps.count == 0)
        }
        if index == 90 { #expect(engine.snapshot.phase == .reading && beeps.count == 1) }
    }
    let live = engine.snapshot
    #expect(live.frames == 181 && abs(live.elapsed - 3) < 1e-9 && live.hasAudio && live.audioPath == "manual")
    #expect(abs(live.framesPerSecond - 60) < 0.01)
    #expect(live.level > 0.7 && live.level < 0.85, "a 0.2 amplitude tone is about −17 dBFS, level \(live.level)")
    #expect(live.bars.count == 8 && live.bars.contains { $0.name == "jawOpen" })
    let result = try engine.endTake()
    #expect(beeps.count == 1 && source.fallbackRequests == 0)
    #expect(engine.snapshot.phase == .idle && !engine.isRecording)
    let read = try FaceCapture.read(result.bundle)
    #expect(read.frames == capture.frames && read.manifest.clock.audio == "manual")
    #expect(read.manifest.device.capabilities == ["truedepth"])
    #expect(throws: CaptureError.self) { try engine.endTake() }
}

@Test func cameraFailureFreezesTheTakeBeforeResumedFramesAndMicrophoneCallbacks() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    defer { engine.stop() }
    let live = Counter()
    engine.onFrame { _ in live.add() }
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let wave = try WAV.decode(try #require(capture.audio))
    try engine.start()
    try engine.beginTake(configuration(folder, source))
    let start = capture.frames[0].timestamp
    source.send(.audio(AudioChunk(time: start, sampleRate: wave.sampleRate, samples: wave.samples, path: "manual")))
    for frame in capture.frames { source.send(.frame(frame)) }
    source.send(.failed("Camera interrupted"))
    // The UI has not yet polled. A trailing microphone buffer and a resumed
    // camera callback must not turn two seconds into an unimportable 601 s take.
    source.send(.audio(AudioChunk(time: start + 2, sampleRate: wave.sampleRate, samples: [777], path: "late")))
    source.send(.frame(SyntheticFaceCapture.frame(601 * 60)))
    source.send(.failed("Secondary error"))
    let frozen = engine.snapshot
    #expect(frozen.failure == "Camera interrupted" && engine.isRecording && frozen.phase == .reading)
    #expect(frozen.frames == capture.frames.count && frozen.elapsed == 2 && live.count == capture.frames.count)
    #expect(frozen.quality == .noFace && !frozen.hasAudio && frozen.level == 0)
    let saved = try engine.endTake()
    let read = try FaceCapture.read(saved.bundle)
    #expect(read.frames == capture.frames && read.audio == capture.audio && read.speech == capture.speech)
    let library = TakeLibrary(directory: folder)
    let review = try library.review(library.summary(of: saved.bundle))
    #expect(review.duration == 2 && review.trackingGaps.isEmpty && review.audio == capture.audio)
    #expect(throws: CaptureError.self) { try engine.beginTake(configuration(folder, source, name: "Unusable")) }
    #expect(!engine.isRecording && library.takes().count == 1)
}

@Test func interruptedReadingCanBeRecoveredAfterTheEngineExits() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let first = folder.appendingPathComponent("Take.facecapture")
    try capture.write(to: first)
    let saved = try FaceCapture.read(first)
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    var setup = configuration(folder, source)
    setup.captureId = UUID()
    try engine.start()
    try engine.beginTake(setup)
    for frame in capture.frames { source.send(.frame(frame)) }
    let wave = try WAV.decode(try #require(capture.audio))
    source.send(.audio(AudioChunk(time: capture.frames[0].timestamp, sampleRate: wave.sampleRate,
                                  samples: wave.samples, path: "test")))
    engine.stopSource()
    let words = [WordTiming(word: "door", start: 1.6, end: 1.95, confidence: 0.9)]
    #expect(throws: CaptureError.self) { try engine.endTake(words: words) }
    engine.stop()
    let library = TakeLibrary(directory: folder)
    let pending = try #require(library.interruptedTakes().first)
    #expect(pending.captureId == setup.captureId.uuidString && pending.hasAudio && pending.hasWords)
    #expect(library.takes().map(\.captureId) == [saved.manifest.captureId])
    let result = try library.recover(pending)
    let recovered = try FaceCapture.read(result.url)
    #expect(recovered.manifest.captureId == pending.captureId)
    #expect(recovered.frames == capture.frames && recovered.audio == capture.audio)
    #expect(recovered.speech == capture.speech && recovered.words == words)
    #expect(try FaceCapture.read(first) == saved)
    #expect(library.takes().count == 2 && library.interruptedTakes().isEmpty)
    #expect(throws: CaptureError.self) { try library.recover(pending) }
}

@Test func recoveryRefusesChangedOrUnlistedPayloadsAndContestedNames() throws {
    let folder = try scratchFolder()
    let files = FileManager.default
    defer { try? files.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    let recorder = try TakeRecorder(configuration(folder, ReplayFaceSource(capture)))
    for frame in capture.frames { recorder.append(frame) }
    #expect(library.interruptedTakes().isEmpty)
    _ = try recorder.stop()
    let pending = try #require(library.interruptedTakes().first)
    let frames = pending.url.appendingPathComponent(FaceCapture.framesFile)
    let original = try Data(contentsOf: frames)
    var damaged = original
    damaged[damaged.count - 1] ^= 1
    try damaged.write(to: frames)
    #expect(throws: CaptureError.self) { try library.recover(pending) }
    #expect(throws: CaptureError.self) { try recorder.seal() }
    try original.write(to: frames)
    let other = pending.url.appendingPathComponent("private.txt")
    try damaged.write(to: other)
    #expect(throws: CaptureError.self) { try library.recover(pending) }
    #expect(throws: CaptureError.self) { try recorder.seal(words: []) }
    #expect(try Data(contentsOf: other) == damaged)
    try files.removeItem(at: other)
    let occupied = folder.appendingPathComponent("Recovered-" + pending.captureId + ".facecapture")
    try files.createSymbolicLink(at: occupied, withDestinationURL: other)
    #expect(throws: CaptureError.self) { try library.recover(pending) }
    #expect(try files.destinationOfSymbolicLink(atPath: occupied.path) == other.path)
    #expect(library.interruptedTakes() == [pending])
    try files.removeItem(at: occupied)
    let saved = try library.recover(pending)
    #expect(try FaceCapture.read(saved.url).frames == capture.frames)
    // The recorder may outlive the recovery. A replacement at its old path,
    // even an identical copy, is no longer its directory to publish or delete.
    try files.copyItem(at: saved.url, to: pending.url)
    #expect(throws: CaptureError.self) { try recorder.seal() }
    recorder.cancel()
    #expect(try FaceCapture.read(pending.url).frames == capture.frames)
}

@Test func engineAsksForTheAudioFallbackAfterOneSilentSecond() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 2, audio: false)
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    try engine.start()
    try engine.beginTake(configuration(folder, source))
    for frame in capture.frames.prefix(60) { source.send(.frame(frame)) }
    #expect(source.fallbackRequests == 0)
    source.send(.frame(capture.frames[60]))
    #expect(source.fallbackRequests == 1)
    // The fallback path now delivers audio, and the manifest names it.
    for frame in capture.frames[61...] {
        source.send(.audio(AudioChunk(time: frame.timestamp, sampleRate: 48_000, samples: [Int16](repeating: 12_000, count: 800),
                                      path: "AVAudioEngine.hostTime")))
        source.send(.frame(frame))
    }
    #expect(source.fallbackRequests == 1)
    let word = WordTiming(word: "door", start: 1.6, end: 1.9, confidence: 1)
    let result = try engine.endTake { speech in
        let duration = WordTimings.duration(ofSpeech: speech)
        #expect(duration == 2)
        return WordTimings.resolve(.words([word]), duration: duration)
    }
    let read = try FaceCapture.read(result.bundle)
    #expect(read.manifest.clock.audio == "AVAudioEngine.hostTime")
    #expect(read.studio.audio?.firstSampleTime == capture.frames[61].timestamp)
    let raw = try WAV.decode(try #require(read.audio))
    #expect(raw.samples.count == 48_000 && raw.samples.allSatisfy { $0 == 12_000 })
    let speech = try WAV.decode(try #require(read.speech))
    try #require(speech.samples.count == 48_000)
    #expect(speech.samples.prefix(24_400).allSatisfy { $0 == 0 })
    #expect(speech.samples[24_400] > 11_900 && speech.samples.last == 12_000)
    #expect(read.words == [word])
}

@Test func engineReportsTrackingLossFailureAndCancel() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 1, audio: false)
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    try engine.start()
    var lost = capture.frames[1]
    lost.flags = 0
    source.send(.frame(lost))
    #expect(engine.snapshot.quality == .noFace)
    var limited = capture.frames[2]
    limited.flags = FaceFrame.trackedFlag
    source.send(.frame(limited))
    #expect(engine.snapshot.quality == .limited)
    try engine.beginTake(configuration(folder, source))
    source.send(.frame(capture.frames[3]))
    engine.cancelTake()
    #expect(!engine.isRecording)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    source.send(.failed("The camera is in use."))
    source.send(.ended)
    #expect(engine.snapshot.failure == "The camera is in use." && engine.snapshot.ended)
}

@Test func libraryListsNumbersAndDeletesTakes() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    #expect(library.takes().isEmpty && library.nextTake(line: 1) == 1)
    var capture = try SyntheticFaceCapture.make(seconds: 1)
    try capture.write(to: folder.appendingPathComponent("A.facecapture"))
    capture.studio.take = 2
    capture.manifest.createdAt = "2026-12-14T00:00:00Z"
    try capture.write(to: folder.appendingPathComponent("B.facecapture"))
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("Broken.facecapture"), withIntermediateDirectories: true)
    let takes = library.takes()
    #expect(takes.map(\.id) == ["B.facecapture", "A.facecapture"])
    #expect(takes[0].take == 2 && takes[0].hasAudio && !takes[0].hasWords && takes[0].frameCount == 61)
    let onDisk = try FileManager.default.contentsOfDirectory(atPath: takes[0].url.path).reduce(0) {
        $0 + ((try? Data(contentsOf: takes[0].url.appendingPathComponent($1)).count) ?? 0)
    }
    #expect(takes[0].bytes == onDisk && library.bytesUsed == onDisk * 2)
    #expect(library.nextTake(line: 1) == 3 && library.nextTake(line: 2) == 1)
    let name = library.name(line: 1, take: 3, date: Date(timeIntervalSince1970: 1_797_120_000))
    #expect(name == "Face-20261213-000000-L1-T3")
    try library.delete(takes[1])
    #expect(library.takes().count == 1)
    #expect(try library.deleteAll() == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Broken.facecapture"])
}

@Test func retakeOnlyReplacesItsOwnRecordingAfterValidation() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 2)
    capture.studio.take = 3
    let originalURL = folder.appendingPathComponent("Original.facecapture")
    try capture.write(to: originalURL)
    let original = try library.summary(of: originalURL)
    let before = try FaceCapture.read(originalURL)
    let replacementURL = folder.appendingPathComponent("Retake.facecapture")
    capture.manifest.captureId = UUID().uuidString
    try capture.write(to: replacementURL)
    let replacement = try library.summary(of: replacementURL)

    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: original) }
    let frames = replacementURL.appendingPathComponent(FaceCapture.framesFile)
    let valid = try Data(contentsOf: frames)
    try Data(valid.dropLast()).write(to: frames)
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: replacement) }
    #expect(try FaceCapture.read(originalURL) == before)
    try valid.write(to: frames)
    try library.finishRetake(of: original, with: replacement)
    #expect(library.takes() == [replacement])
    #expect(try FaceCapture.read(replacementURL).captureId == replacement.captureId)
}

@Test func retakeAndDeleteRejectSameSizeManifestChanges() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 2)
    capture.studio.take = 1
    capture.manifest.notes = "First note"
    let originalURL = folder.appendingPathComponent("Original.facecapture")
    try capture.write(to: originalURL)
    let original = try library.summary(of: originalURL)
    capture.manifest.captureId = UUID().uuidString
    let retakeURL = folder.appendingPathComponent("Retake.facecapture")
    try capture.write(to: retakeURL)
    let retake = try library.summary(of: retakeURL)

    func updateNotes(_ take: TakeSummary) throws -> TakeSummary {
        var manifest = try FaceCapture.read(take.url).manifest
        manifest.notes = "Other note"
        try CaptureJSON.encode(manifest).write(to: take.url.appendingPathComponent(CaptureBundle.manifestName))
        let changed = try library.summary(of: take.url)
        try #require(changed.bytes == take.bytes && changed.captureId == take.captureId)
        #expect(changed != take)
        return changed
    }
    let newRetake = try updateNotes(retake)
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: retake) }
    let newOriginal = try updateNotes(original)
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: newRetake) }
    #expect(throws: CaptureError.self) { try library.delete(original) }
    #expect(try library.summary(of: originalURL) == newOriginal)
    #expect(try library.summary(of: retakeURL) == newRetake)
}

@Test func retakeRefusesChangedPromptsMissingSoundAndReusedNames() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 2)
    capture.studio.take = 1
    func save(_ name: String, _ source: FaceCapture) throws -> TakeSummary {
        var next = source
        next.manifest.captureId = UUID().uuidString
        let url = folder.appendingPathComponent(name + ".facecapture")
        try next.write(to: url)
        return try library.summary(of: url)
    }
    let original = try save("Original", capture)
    var muted = try SyntheticFaceCapture.make(seconds: 2, audio: false)
    muted.studio.take = 1
    let silent = try save("Silent", muted)
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: silent) }
    for until in [-1.0, SyntheticFaceCapture.neutralSeconds] {
        var lost = capture
        for i in lost.frames.indices where lost.frames[i].timestamp - SyntheticFaceCapture.firstTimestamp > until {
            lost.frames[i].flags &= ~FaceFrame.trackedFlag
        }
        let noReading = try save(until < 0 ? "Untracked" : "OnlyNeutral", lost)
        #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: noReading) }
        #expect(try library.summary(of: original.url) == original)
        #expect(try library.summary(of: noReading.url) == noReading)
    }
    let replacement = try save("Replacement", capture)
    capture.studio.prompt.text = "A new prompt."
    let changed = try save("Changed", capture)
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: changed) }
    #expect(try library.summary(of: original.url) == original)
    try library.delete(original)
    let reused = try save("Original", capture)
    #expect(throws: CaptureError.self) { try library.delete(original) }
    let other = TakeLibrary(directory: folder.appendingPathComponent("Other"))
    #expect(throws: CaptureError.self) { try other.delete(reused) }
    #expect(throws: CaptureError.self) { try library.finishRetake(of: original, with: replacement) }
    #expect(try library.summary(of: reused.url) == reused)
}

@Test func scriptChecksCapacityAcrossImportsWithoutChangingExistingLines() throws {
    let lines = try Script.lines(from: String(repeating: "Hi\r\n\n", count: Script.maximumLines - 1))
    let last = try Script.lines(from: "  あ  \u{2028}  ")
    let full = try Script.appending(last, to: lines)
    #expect(full.count == Script.maximumLines && full.last?.language == "ja")
    #expect(throws: CaptureError.self) { try Script.appending(last, to: full) }
    #expect(full.first?.id == lines.first?.id && full.last?.text == "あ")
    #expect(throws: CaptureError.self) { try Script.lines(from: String(repeating: "Hi\n", count: Script.maximumLines + 1)) }
}

@Test func scriptReadsPlainTextAndSpeechInfo() throws {
    let plain = try Script.lines(from: Data("Hold the door.\n\n  Over here!  \r\nドアを押さえて。\n".utf8))
    #expect(plain.map(\.text) == ["Hold the door.", "Over here!", "ドアを押さえて。"])
    #expect(plain.map(\.language) == ["en", "en", "ja"])
    let json = try Script.lines(from: Data(#"[{"text":"Run.","emotion":"fear","visemes":[]},{"line":{"text":"待って"}},{"text":" "},{"text":"Hm","emotion":"bored"}]"#.utf8))
    #expect(json.map(\.text) == ["Run.", "待って", "Hm"])
    #expect(json.map(\.emotion) == ["fear", nil, nil] && json[1].language == "ja")
    #expect(throws: CaptureError.self) { try Script.lines(from: Data(#"{"visemes":[]}"#.utf8)) }
    #expect(Script.locale(for: "ja") == "ja-JP" && Script.locale(for: "en") == "en-US")
}

@Test func deletionMustNotSweepUncheckedPayloadsAndPendingFolders() throws {
    let root = try scratchFolder()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let library = TakeLibrary(directory: root)
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let saved = root.appendingPathComponent("A.facecapture")
    try capture.write(to: saved)
    let take = try library.summary(of: saved)
    let note = saved.appendingPathComponent("notes.txt")
    let bytes = Data("private".utf8)
    try bytes.write(to: note)
    #expect(throws: CaptureError.self) { try library.delete(take) }
    #expect((try? Data(contentsOf: note)) == bytes)
    let pending = root.appendingPathComponent(".recording-" + UUID().uuidString)
    try fm.createDirectory(at: pending, withIntermediateDirectories: false)
    try bytes.write(to: pending.appendingPathComponent("frames.bin"))
    _ = try? library.deleteAll()
    #expect((try? Data(contentsOf: pending.appendingPathComponent("frames.bin"))) == bytes)
}

@Test func deletionMustRefuseReplacedMediaUnderTheSameManifest() throws {
    let root = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = TakeLibrary(directory: root)
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let saved = root.appendingPathComponent("B.facecapture")
    try capture.write(to: saved)
    let take = try library.summary(of: saved)
    let audio = saved.appendingPathComponent(FaceCapture.audioFile)
    var changed = try Data(contentsOf: audio)
    changed[changed.count - 1] ^= 1
    try changed.write(to: audio)
    #expect(throws: CaptureError.self) { try library.delete(take) }
    #expect((try? Data(contentsOf: audio)) == changed)
}

@Test func reviewUsesCaptureClockAndKeepsShortExpressionsAndTroubleSpots() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 8)
    capture.studio.audio?.firstSampleTime += 0.25
    capture.frames[105].flags &= ~FaceFrame.trackedFlag
    capture.frames[106].flags &= ~FaceFrame.cameraNormalFlag
    capture.frames[190].flags &= ~FaceFrame.cameraNormalFlag
    capture.frames[120].timestamp += 0.005
    capture.words = [.init(word: "声", start: 1.9, end: 2.1, confidence: 1)]
    let url = folder.appendingPathComponent("Clock.facecapture")
    try capture.write(to: url)
    let take = try library.summary(of: url)
    let review = try library.review(take)
    #expect(review.reliableCount == capture.frames.count - 3)
    #expect(review.unreliableStarts == [105, 190])
    #expect(review.trackingGaps.isEmpty && review.nextGap(after: 0) == nil)
    #expect(review.samples.count == capture.frames.count)
    #expect(review.frameIndex(at: -1) == 0)
    #expect(review.frameIndex(at: 2.001) == 119)
    #expect(review.frameIndex(at: 2.006) == 120)
    #expect(review.frameIndex(at: 100) == capture.frames.count - 1)
    #expect(review.audioPosition(at: 0) == -0.25)
    #expect(review.audioPosition(at: 1.5) == 1.25)
    #expect(review.audio == capture.audio)
    #expect(review.envelope.count == 360)
    #expect(review.envelope.map(\.blink).max() == review.samples.map(\.blink).max())
    #expect(review.envelope.contains { $0.warning })
    #expect(review.word(at: 2) == "声" && review.word(at: 2.1) == nil)
    #expect(review.neutralEnd == 1.5 && review.duration == 8)
    capture.studio.audio?.firstSampleTime -= 0.75
    let early = folder.appendingPathComponent("Early.facecapture")
    try capture.write(to: early)
    #expect(try library.review(library.summary(of: early)).audioPosition(at: 1) == 1.5)
}

@Test func reviewFindsSensorStallBetweenReliableFrames() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 0.4, rate: 10, audio: false)
    capture.frames.remove(at: 2) // No callback at 1000.2 s, so no frame can carry a warning.
    capture.studio.frameCount = capture.frames.count
    capture.studio.neutral.end = 0.1
    let url = folder.appendingPathComponent("Stall.facecapture")
    try capture.write(to: url)
    let take = try library.summary(of: url)
    let review = try library.review(take)
    #expect(take.droppedFrames == 0 && review.reliableCount == 4 && review.unreliableStarts.isEmpty)
    #expect(review.trackingGaps.count == 1)
    let gap = try #require(review.nextGap(after: 0))
    #expect(gap.start == review.samples[1].time && gap.end == review.samples[2].time)
    #expect(abs(gap.midpoint - 0.2) < 1e-9 && review.frameIndex(at: gap.midpoint) == 1)
    #expect(review.gap(at: gap.midpoint) == gap)
    #expect(review.gap(at: gap.start) == nil && review.gap(at: gap.end) == nil)
    #expect(review.nextGap(after: review.duration) == gap)
    #expect(try FaceCapture.read(url).frames == capture.frames)
}

@Test func reviewNavigatesLeadingInteriorAndTrailingTrackingGaps() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = TakeLibrary(directory: folder)
    var capture = try SyntheticFaceCapture.make(seconds: 1, rate: 10, audio: false)
    for i in [0, 1, 4, 8, 9, 10] { capture.frames[i].flags &= ~FaceFrame.trackedFlag }
    capture.frames[6].flags &= ~FaceFrame.cameraNormalFlag // Still supplies a tracked pose.
    let url = folder.appendingPathComponent("Edges.facecapture")
    try capture.write(to: url)
    let review = try library.review(library.summary(of: url))
    #expect(review.unreliableStarts == [0, 4, 6, 8])
    #expect(review.trackingGaps.count == 3)
    let first = try #require(review.nextGap(after: 0))
    let middle = try #require(review.nextGap(after: first.midpoint))
    let last = try #require(review.nextGap(after: middle.midpoint))
    #expect(review.gap(at: 0) == first && review.gap(at: review.duration) == last)
    #expect(first.end == review.samples[2].time && last.start == review.samples[7].time)
    #expect(middle.start == review.samples[3].time && middle.end == review.samples[5].time)
    #expect(review.gap(at: review.samples[6].time) == nil)
    #expect(review.nextGap(after: last.midpoint) == first)
}

@Test func snapshotCopiesOnlyReviewedPayloadsAndIsReleasedWithTheRecipient() throws {
    let root = try scratchFolder()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let library = TakeLibrary(directory: root)
    let capture = try SyntheticFaceCapture.make(seconds: 2, audio: false)
    let source = root.appendingPathComponent("Review.facecapture")
    try capture.write(to: source)
    let original = try library.summary(of: source)
    let second = root.appendingPathComponent("Later.facecapture")
    try capture.write(to: second)
    let later = try library.summary(of: second)
    let note = second.appendingPathComponent("notes.txt")
    try Data("private".utf8).write(to: note)
    #expect(throws: CaptureError.self) { try library.delete([original, later]) }
    #expect(try library.summary(of: source) == original)
    let review = try library.review(later)
    #expect(review.audio == nil && review.audioPosition(at: 0) == nil && review.words.isEmpty)
    var snapshot: TakeSnapshot? = try library.snapshot(later)
    let url = try #require(snapshot?.url)
    #expect(url.lastPathComponent == later.id && url != second)
    #expect(!fm.fileExists(atPath: url.appendingPathComponent("notes.txt").path))
    try fm.removeItem(at: note)
    try library.delete(later)
    var next = capture
    next.manifest.captureId = UUID().uuidString
    try next.write(to: second)
    #expect(throws: CaptureError.self) { try library.snapshot(later) }
    #expect(throws: CaptureError.self) { try library.review(later) }
    #expect(try FaceCapture.read(url).manifest.captureId == later.captureId)
    snapshot = nil
    #expect(!fm.fileExists(atPath: url.deletingLastPathComponent().path))
}
