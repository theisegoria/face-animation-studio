import Foundation
import Synchronization
import Testing
import CompanionLink
import ARKit
import CompanionFormat
import CompanionFixtures
import FaceCaptureCore
@testable import FaceCapture

@Test func blendShapeTableMatchesTheStudioOrder() {
    #expect(LiveFaceSource.locations.count == 52)
    #expect(Set(LiveFaceSource.locations.map(\.rawValue)).count == 52)
    // ARKit spells its raw values with _L and _R. Spelled out, they are the studio's names in order.
    let spelled = LiveFaceSource.locations.map {
        $0.rawValue.replacingOccurrences(of: "_L", with: "Left").replacingOccurrences(of: "_R", with: "Right")
    }
    #expect(spelled == FaceFrame.blendShapeNames)
}

@Test func deviceFactsNameAModelIdentifier() {
    #expect(!DeviceFacts.model.isEmpty && !DeviceFacts.model.contains(" "))
    #expect(DeviceFacts.device.systemVersion.hasPrefix("27"))
}

@Test func fixtureRoundTripsOnTheSimulator() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let capture = try SyntheticFaceCapture.make(seconds: 2)
    let bundle = folder.appendingPathComponent("A.facecapture")
    try capture.write(to: bundle)
    #expect(try FaceCapture.read(bundle) == capture)
}

@Test func lateMicrophoneKeepsSpeechAndPhoneReviewInSync() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixture = try SyntheticFaceCapture.make(seconds: 2, audio: false)
    let source = ReplayFaceSource(fixture, pace: .immediate)
    let recorder = try TakeRecorder(.init(directory: folder, name: "Delayed", prompt: fixture.studio.prompt,
                                          app: fixture.manifest.app, source: source.info))
    for frame in fixture.frames { recorder.append(frame) }
    recorder.append(AudioChunk(time: fixture.frames[75].timestamp, sampleRate: 48_000,
                               samples: [Int16](repeating: 8_000, count: 24_000), path: "AVAudioEngine.hostTime"))
    let url = try recorder.finish().bundle
    let library = TakeLibrary(directory: folder)
    let review = try library.review(library.summary(of: url))
    #expect(review.audioPosition(at: 1.25) == 0)
    let saved = try FaceCapture.read(url)
    #expect(saved.audio == review.audio)
    let speech = try WAV.decode(try #require(saved.speech))
    #expect(speech.sampleRate == 24_000 && speech.samples.count == 48_000)
    #expect(speech.samples.firstIndex(where: { $0 > 1_000 }) == 30_000)
    #expect(speech.samples.suffix(6_000).allSatisfy { $0 == 0 })
}

private final class InterruptedSource: FaceSource {
    let info: FaceSourceInfo
    private let callback = Mutex<(@Sendable (FaceSourceEvent) -> Void)?>(nil)
    init(_ fixture: CompanionFormat.FaceCapture) { info = ReplayFaceSource(fixture).info }
    func start(_ handler: @escaping @Sendable (FaceSourceEvent) -> Void) {
        callback.withLock { $0 = handler }
    }
    func stop() { callback.withLock { $0 = nil } }
    func send(_ event: FaceSourceEvent) {
        let handler = callback.withLock { $0 }
        handler?(event)
    }
}

@MainActor private final class TestPhone {
    var unlocked = true
}

@MainActor @Test func cameraInterruptionSavesWithoutStopAndKeepsTheOriginalOnRetake() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "CameraInterruption-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let phone = TestPhone()
    let model = AppModel(arguments: ["-replaySynthetic", "-skipFirstRun"], defaults: defaults,
                         link: LinkModel(store: MemorySecretStore()), documentsDirectory: root,
                         protectedDataAvailable: { phone.unlocked })
    defer {
        model.stopEngine()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let fixture = try SyntheticFaceCapture.make(seconds: 2)
    let wave = try WAV.decode(try #require(fixture.audio))
    @MainActor func interruptReading(retake: Bool, duringCountdown: Bool = false) async throws {
        let before = model.takes
        let source = InterruptedSource(fixture)
        model.startEngine(using: source)
        if retake { model.retake() } else { model.record() }
        try #require(model.isRecording)
        source.send(.audio(AudioChunk(time: fixture.frames[0].timestamp, sampleRate: wave.sampleRate,
                                      samples: wave.samples, path: "manual")))
        for frame in fixture.frames.prefix(duringCountdown ? 3 : fixture.frames.count) { source.send(.frame(frame)) }
        phone.unlocked = !retake
        source.send(.failed("Camera interrupted"))
        source.send(.frame(SyntheticFaceCapture.frame(601 * 60)))
        if !phone.unlocked {
            for _ in 0..<120 where !model.waitingForUnlock { try await Task.sleep(for: .milliseconds(40)) }
            try #require(model.waitingForUnlock && model.isRecording && !model.sealing)
            model.stopTake()
            model.leaveCapture()
            model.refreshTakes()
            #expect(!model.prepareToScanCode() && !model.canEditScript)
            #expect(model.takes == before && model.library.takes() == before)
            #expect(model.engine?.isRecording == true && model.waitingForUnlock && !model.sealing)
            phone.unlocked = true
        }
        for _ in 0..<120 where model.snapshot.failure == nil || model.isRecording || model.sealing {
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(model.snapshot.failure == "Camera interrupted" && !model.sealing && !model.isRecording)
        #expect(!model.waitingForUnlock && !model.canRecord && model.interrupted.isEmpty)
    }
    try await interruptReading(retake: false)
    let original = try #require(model.lastTake)
    let saved = try FaceCapture.read(original.url)
    #expect(saved.frames == fixture.frames && saved.audio == fixture.audio && saved.speech == fixture.speech)
    #expect(!original.hasWords && original.durationSeconds == 2 && model.takes == [original])
    model.restartAfterFailure()
    #expect(model.canRetake && model.snapshot.failure == nil && !model.isRecording)
    model.stopEngine()

    try await interruptReading(retake: true)
    #expect(model.lastTake == original && model.takes.count == 2 && model.takes.contains(original))
    #expect(try FaceCapture.read(original.url) == saved)
    let partial = try #require(model.takes.first { $0 != original })
    let review = try model.library.review(partial)
    #expect(review.duration == 2 && review.audio == fixture.audio && review.trackingGaps.isEmpty)
    let snapshot = await model.prepareShare(partial)
    let copy = try #require(snapshot)
    #expect(try FaceCapture.read(copy.url).frames == fixture.frames)
    model.stopEngine()
    let beforeCountdown = model.takes
    try await interruptReading(retake: true, duringCountdown: true)
    #expect(model.lastTake == original && model.library.takes() == beforeCountdown)
    #expect(try FaceCapture.read(original.url) == saved)
}

@MainActor @Test func resetKeepsSavedTakesScriptPreferencesAndPairing() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "FaceCaptureTests-" + UUID().uuidString
    let settings = try #require(UserDefaults(suiteName:suite))
    defer {
        try? fm.removeItem(at:root)
        settings.removePersistentDomain(forName:suite)
    }
    let link = LinkModel(store: MemorySecretStore(), discoveryEnabled: false)
    let code = PairingCode(leafSHA256:String(repeating:"cd", count:32), token:CompanionLink.randomToken(),
                           expires:Date().addingTimeInterval(300), instance:"B", name:"Studio Mac", studio:"face-animation")
    let text = String(decoding:try code.encoded(), as:UTF8.self)
    try #require(link.accept(scanned:text))
    let live = AppModel(arguments:["-replaySynthetic"], defaults:settings, link:link, documentsDirectory:root)
    live.preferredRate = 44_100
    live.firstRunDone = true
    live.lines.removeLast()
    let script = root.appendingPathComponent("script.json")
    let original = try Data(contentsOf:script)
    let fixture = try SyntheticFaceCapture.make(seconds: 2)
    let capture = live.library.directory.appendingPathComponent("Keep.facecapture")
    try fixture.write(to:capture)
    let reset = AppModel(arguments:["-replaySynthetic","-resetState"], defaults:settings, link:link, documentsDirectory:root)
    try #require(reset.library.directory != live.library.directory)
    let scratch = reset.library.directory.deletingLastPathComponent()
    try #require(scratch.lastPathComponent.hasPrefix("FaceTest-"))
    try #require(scratch.deletingLastPathComponent().standardizedFileURL.path == fm.temporaryDirectory.standardizedFileURL.path)
    defer { try? fm.removeItem(at:scratch) }
    #expect(reset.takes.isEmpty && reset.lines.count == 3 && reset.link.macs.isEmpty)
    #expect(reset.preferredRate == 0 && !reset.firstRunDone)
    reset.preferredRate = 48_000
    reset.lines.removeFirst()
    #expect(try FaceCapture.read(capture) == fixture)
    #expect(try Data(contentsOf:script) == original)
    #expect(settings.integer(forKey:"preferredRate") == 44_100 && settings.bool(forKey:"firstRunDone"))
    #expect(link.macs.count == 1 && link.canSend)
}

@MainActor @Test func replayTakeIsRecordedAndListed() async throws {
    let suite = "FaceCaptureTests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(arguments: ["-replaySynthetic", "-resetState", "-skipFirstRun"], defaults: defaults)
    let scratch = model.library.directory.deletingLastPathComponent()
    try #require(scratch.lastPathComponent.hasPrefix("FaceTest-"))
    try #require(scratch.deletingLastPathComponent().standardizedFileURL.path == FileManager.default.temporaryDirectory.standardizedFileURL.path)
    defer { model.stopEngine(); try? FileManager.default.removeItem(at: scratch) }
    #expect(model.mode == .replay && model.takes.isEmpty && model.lines.count == 3 && model.firstRunDone)
    model.startEngine()
    #expect(model.engine != nil)
    model.record()
    #expect(model.message == nil)
    #expect(!model.prepareToScanCode())
    #expect(model.engine?.isRecording == true)
    try await Task.sleep(for: .seconds(2.2))
    #expect(model.snapshot.phase == .reading)
    #expect(model.snapshot.quality == .good && model.snapshot.bars.count == 8)
    model.stopTake()
    #expect(!model.prepareToScanCode())
    for _ in 0..<100 where model.sealing { try await Task.sleep(for: .milliseconds(50)) }
    let take = try #require(model.lastTake)
    #expect(take.prompt.text == "Hold the door." && take.prompt.scriptLine == 1 && take.take == 1)
    #expect(take.durationSeconds > 1.8 && take.durationSeconds < 6, "duration \(take.durationSeconds)")
    #expect(take.droppedFrames == 0)
    #expect(take.hasAudio)
    #expect(model.takes == [take])
    #expect(model.takeCount(line: 1) == 1)
    let read = try FaceCapture.read(take.url)
    #expect(read.frames.count == take.frameCount && read.manifest.clock.source == "replay:synthetic")
    #expect(read.manifest.app.name == "Face Capture" && read.manifest.device.model == "synthetic")
    // The replayed tone holds no speech: the take carries an empty, valid words.json.
    #expect(read.words == [] && read.manifest.files.contains { $0.path == "words.json" && $0.role == "words" })
    let line = model.lines[0]
    model.lines[0].text = "A different line."
    #expect(!model.canRetake && model.reviewedTake == nil)
    #expect(model.takeCount(line: 1) == 0)
    model.retake()
    #expect(!model.isRecording && model.takes == [take])
    model.lines[0] = line
    #expect(model.takeCount(line: 1) == 1)
    #expect(model.reviewedTake == take)
    model.retake()
    #expect(model.isRecording && !model.canEditScript && model.library.takes() == [take])
    model.stopEngine()
    #expect(model.canEditScript && model.reviewedTake == take)
    #expect(try FaceCapture.read(take.url) == read)
    model.startEngine()
    #expect(model.canRetake)
    model.retake()
    #expect(model.takes == [take] && model.isRecording)
    model.stopTake()
    #expect(model.canEditScript && model.reviewedTake == take)
    #expect(try FaceCapture.read(take.url) == read)
    model.retake()
    for _ in 0..<100 where model.snapshot.phase != .reading { try await Task.sleep(for: .milliseconds(50)) }
    try #require(model.snapshot.phase == .reading)
    try await Task.sleep(for: .milliseconds(200))
    model.stopTake()
    for _ in 0..<100 where model.sealing { try await Task.sleep(for: .milliseconds(50)) }
    #expect(model.lastTake?.take == 1 && model.takes.count == 1)
    #expect(model.lastTake?.captureId != take.captureId)
    #expect(!FileManager.default.fileExists(atPath: take.url.path))
    let saved = try #require(model.reviewedTake)
    let before = try FaceCapture.read(saved.url)
    model.retake()
    try #require(model.isRecording)
    model.step(1)
    #expect(model.lineIndex == 0)
    // Bypass the disabled script controls to simulate a delayed change arriving during capture.
    let script = model.lines
    defer { model.lines = script; model.lineIndex = 0 }
    model.lineIndex = 1
    model.lines.removeFirst()
    #expect(model.currentLine == line && model.currentLineNumber == 1 && model.currentLineCount == 3)
    for _ in 0..<100 where model.snapshot.phase != .reading { try await Task.sleep(for: .milliseconds(50)) }
    try #require(model.snapshot.phase == .reading)
    try await Task.sleep(for: .milliseconds(200))
    model.stopTake()
    #expect(model.sealing && !model.canEditScript && model.currentLine == line)
    for _ in 0..<100 where model.sealing { try await Task.sleep(for: .milliseconds(50)) }
    #expect(model.canEditScript && model.currentLine == model.lines[1] && model.currentLineCount == 2)
    #expect(model.reviewedTake == nil && !model.canRetake)
    #expect(model.message?.contains("Both recordings") == true)
    #expect(model.takes.count == 2 && model.takes.contains(saved))
    #expect(model.takes.allSatisfy { $0.prompt == saved.prompt && $0.take == saved.take })
    #expect(try FaceCapture.read(saved.url) == before)
    #expect(model.prepareToScanCode())
    #expect(model.engine == nil)
    // A relaunch finds a stopped take. It remains private until the user
    // chooses recovery, even across a deletion of the previously shown list.
    var checkpoint = before
    checkpoint.manifest.captureId = UUID().uuidString
    let staging = model.library.directory.appendingPathComponent(".recording-" + checkpoint.manifest.captureId)
    try checkpoint.write(to: staging)
    let reopened = AppModel(arguments: ["-replaySynthetic", "-skipFirstRun"], defaults: defaults,
                            link: LinkModel(store: MemorySecretStore()),
                            documentsDirectory: model.library.directory.deletingLastPathComponent())
    let pending = try #require(reopened.interrupted.first)
    let reviewed = reopened.takes
    #expect(reviewed.count == 2 && pending.captureId == checkpoint.manifest.captureId)
    await reopened.recover(pending)
    #expect(reopened.interrupted.isEmpty && reopened.recoveryError == nil)
    #expect(reopened.takes.count == 3 && !reopened.sealing)
    #expect(try FaceCapture.read(saved.url) == before)
    let copy = await reopened.prepareShare(saved)
    let shared = try #require(copy)
    #expect(shared.url != saved.url && reopened.preparingID == nil)
    #expect(try FaceCapture.read(shared.url) == before)
    await reopened.delete(reviewed)
    #expect(!reopened.deleting && reopened.libraryError == nil)
    #expect(try FaceCapture.read(shared.url) == before)
    let recovered = try #require(reopened.takes.first)
    #expect(reopened.takes.count == 1 && recovered.captureId == pending.captureId)
    #expect(try FaceCapture.read(recovered.url).frames == before.frames)
    // A tab change between tapping Stop and the asynchronous save must
    // release the source without losing ownership of the writer.
    reopened.startEngine()
    reopened.record()
    for _ in 0..<100 where reopened.snapshot.frames < 8 { try await Task.sleep(for: .milliseconds(40)) }
    try #require(reopened.snapshot.frames >= 8)
    reopened.leaveCapture()
    #expect(reopened.engine?.isRecording == true)
    reopened.stopTake()
    reopened.leaveCapture()
    #expect(reopened.engine == nil)
    for _ in 0..<100 where reopened.sealing { try await Task.sleep(for: .milliseconds(50)) }
    #expect(reopened.takes.count == 2 && reopened.interrupted.isEmpty)
    #expect(reopened.message == nil && reopened.engine == nil)
    model.refreshTakes()
}

@MainActor @Test func pairingTrustsOneMacAndRevokingForgetsIt() throws {
    let link = LinkModel(store: MemorySecretStore(), discoveryEnabled: false)
    #expect(link.macs.isEmpty && !link.canSend)
    #expect(!link.accept(scanned: "not a code") && link.failure == "This is not a studio pairing code.")
    let expired = PairingCode(leafSHA256: String(repeating: "ab", count: 32), token: CompanionLink.randomToken(),
                              expires: Date().addingTimeInterval(-1), instance: "A", name: "Old Mac", studio: "face-animation")
    #expect(!link.accept(scanned: String(decoding: try expired.encoded(), as: UTF8.self)))
    #expect(link.failure == "The pairing code has expired. Show a new one on the Mac." && link.macs.isEmpty)
    let code = PairingCode(leafSHA256: String(repeating: "cd", count: 32), token: CompanionLink.randomToken(),
                           expires: Date().addingTimeInterval(300), instance: "B", name: "Studio Mac", studio: "face-animation")
    #expect(link.accept(scanned: String(decoding: try code.encoded(), as: UTF8.self)))
    link.stopBrowsing()
    #expect(link.macs.map(\.name) == ["Studio Mac"] && link.canSend && link.failure == nil)
    // Without the Mac on the network nothing is sent, and the reason is shown.
    link.startLive()
    #expect(!link.live && link.failure?.hasPrefix("The Mac was not found on this network.") == true)
    link.revoke(try #require(link.macs.first))
    #expect(link.macs.isEmpty && !link.canSend && link.status == "Studio Mac is no longer trusted.")
}
