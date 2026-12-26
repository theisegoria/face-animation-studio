import SwiftUI
import UIKit
import AudioToolbox
import CompanionFormat
import CompanionLink
import CompanionFixtures
import FaceCaptureCore

/// Everything the screens share: the script, the captures on this phone and the capture engine.
@MainActor @Observable final class AppModel {
    enum Mode: Equatable {
        case live
        /// The built-in synthetic recording, played through the same pipeline as the sensor.
        case replay
        case unavailable(String)
    }

    static let neutralPrompt = "Look at the lens, relax"
    static let defaultLines = ["Hold the door.", "We should not be here.", "ドアを押さえて。"]

    let library: TakeLibrary
    private let defaults: UserDefaults?
    private let scriptURL: URL
    private let protectedDataAvailable: @MainActor () -> Bool

    var lines: [ScriptLine] { didSet { saveScript() } }
    var lineIndex: Int { didSet { defaults?.set(lineIndex, forKey: "lineIndex") } }
    var takes = [TakeSummary]()
    private(set) var interrupted = [TakeSummary]()
    private(set) var recoveringID: String?
    var recoveryError: String?
    var libraryError: String?
    private(set) var deleting = false
    private(set) var preparingID: String?
    private var countsByPrompt: [FaceCaptureStudio.Prompt: Int] = [:]
    var snapshot = CaptureEngine.Snapshot()
    var mode: Mode
    var lastTake: TakeSummary?
    var message: String?
    var sealing = false
    private(set) var waitingForUnlock = false
    var firstRunDone: Bool { didSet { defaults?.set(firstRunDone, forKey: "firstRunDone") } }
    /// 0 keeps the device's own audio rate.
    var preferredRate: Int { didSet { defaults?.set(preferredRate, forKey: "preferredRate") } }
    var recogniseWords: Bool { didSet { defaults?.set(recogniseWords, forKey: "recogniseWords") } }
    /// Handoff to the Mac. Off unless the owner turns it on: it needs both apps signed by one team.
    var continueOnMac: Bool { didSet { defaults?.set(continueOnMac, forKey: "continueOnMac") } }
    let link: LinkModel

    private(set) var engine: CaptureEngine?
    private(set) var liveSource: LiveFaceSource?
    private var poll: Task<Void, Never>?
    /// Keep the prompter, recogniser and saved metadata on the same reading across tab changes.
    private struct Recording: Sendable {
        let captureId: String
        let line: ScriptLine
        let number: Int
        let lineCount: Int
        let replacing: TakeSummary?
    }
    private var recording: Recording?

    init(arguments: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard,
         link: LinkModel? = nil, documentsDirectory: URL? = nil,
         protectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }) {
        // A UI test needs an empty session, including pairing and script state.
        // Never open or erase the owner's library or Keychain for a reset.
        let reset = arguments.contains("-resetState")
        let preferences = reset ? nil : defaults
        self.defaults = preferences
        self.protectedDataAvailable = protectedDataAvailable
        self.link = reset ? LinkModel(store: MemorySecretStore()) : (link ?? LinkModel())
        let documents = reset
            ? FileManager.default.temporaryDirectory.appendingPathComponent("FaceTest-" + UUID().uuidString, isDirectory: true)
            : (documentsDirectory ?? URL.documentsDirectory)
        library = TakeLibrary(directory: documents.appendingPathComponent("Captures", isDirectory: true))
        scriptURL = documents.appendingPathComponent("script.json")
        if let data = try? Data(contentsOf: scriptURL), let saved = try? JSONDecoder().decode([ScriptLine].self, from: data) {
            lines = saved
        } else {
            lines = Self.defaultLines.map { ScriptLine(text: $0, language: Script.guess($0, default: "en")) }
        }
        lineIndex = preferences?.integer(forKey: "lineIndex") ?? 0
        firstRunDone = preferences?.bool(forKey: "firstRunDone") == true || arguments.contains("-skipFirstRun")
        preferredRate = preferences?.integer(forKey: "preferredRate") ?? 0
        recogniseWords = preferences?.object(forKey: "recogniseWords") as? Bool ?? true
        continueOnMac = preferences?.bool(forKey: "continueOnMac") ?? false
        if arguments.contains("-replaySynthetic") { mode = .replay }
        else if DeviceFacts.tracksFaces { mode = .live }
        else { mode = .unavailable("This device cannot track faces with ARKit. You can still try the app with the built-in synthetic recording.") }
        if !lines.indices.contains(lineIndex) { lineIndex = 0 }
        try? FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true)
        TakeProtection.apply(to: library.directory)
        #if DEBUG && targetEnvironment(simulator)
        // A missing sensor callback has no row on which to set a warning flag.
        if arguments.contains("-replaySynthetic"), arguments.contains("-resetState"),
           arguments.contains("-reviewSensorStall"),
           var fixture = try? SyntheticFaceCapture.make(seconds: 0.4, rate: 10, audio: false) {
            fixture.frames.remove(at: 2)
            fixture.studio.frameCount = fixture.frames.count
            fixture.studio.neutral.end = 0.1
            try? fixture.write(to: library.directory.appendingPathComponent("SensorStall.facecapture"))
        }
        #endif
        refreshTakes()
    }

    private var selectedLine: ScriptLine? { lines.indices.contains(lineIndex) ? lines[lineIndex] : nil }
    var currentLine: ScriptLine? { recording?.line ?? selectedLine }
    var currentLineNumber: Int { recording?.number ?? (selectedLine == nil ? 0 : lineIndex + 1) }
    var currentLineCount: Int { recording?.lineCount ?? lines.count }
    var isRecording: Bool { snapshot.phase != .idle }
    var canEditScript: Bool { !isRecording && !sealing && !deleting && preparingID == nil }
    var canManageTakes: Bool { canEditScript && !link.sending }
    var canRecord: Bool { engine != nil && canEditScript && selectedLine != nil && snapshot.failure == nil && !snapshot.ended }
    var reviewedTake: TakeSummary? {
        guard let lastTake, lastTake.prompt == currentLine?.prompt(at: currentLineNumber) else { return nil }
        return lastTake
    }
    var canRetake: Bool { canRecord && reviewedTake?.take != nil }

    private func stillSelected(_ reading: Recording) -> Bool {
        lineIndex == reading.number - 1 && selectedLine == reading.line
    }

    func takeCount(line number: Int) -> Int {
        guard number > 0, number <= lines.count else { return 0 }
        return countsByPrompt[lines[number - 1].prompt(at: number), default: 0]
    }

    func refreshTakes() {
        // Locked files are not missing takes. Keep the current selection.
        if recording != nil && !protectedDataAvailable() { return }
        takes = library.takes()
        interrupted = library.interruptedTakes().filter { $0.captureId != recording?.captureId }
        countsByPrompt = takes.reduce(into: [:]) { $0[$1.prompt, default: 0] += 1 }
        if let lastTake, !takes.contains(lastTake) { self.lastTake = nil }
    }

    private func saveScript() {
        if let data = try? CaptureJSON.encode(lines) { try? data.write(to: scriptURL, options: [.atomic, .completeFileProtection]) }
        if lineIndex >= lines.count { lineIndex = max(0, lines.count - 1) }
    }

    func step(_ offset: Int) {
        guard !lines.isEmpty, canEditScript else { return }
        lineIndex = min(max(lineIndex + offset, 0), lines.count - 1)
        lastTake = nil
    }

    func useReplay() {
        stopEngine()
        mode = .replay
        startEngine()
    }

    /// Starts the source for the Capture screen. Safe to call again.
    func startEngine() {
        guard engine == nil else { return }
        let source: FaceSource
        switch mode {
        case .unavailable: return
        case .live:
            let live = LiveFaceSource(preferredRate: preferredRate > 0 ? Double(preferredRate) : nil)
            liveSource = live
            source = live
        case .replay:
            guard let capture = try? SyntheticFaceCapture.make() else {
                message = "The synthetic recording could not be made."
                return
            }
            source = ReplayFaceSource(capture, pace: .recorded, loops: 360)
        }
        startEngine(using: source)
    }

    func startEngine(using source: any FaceSource) {
        guard engine == nil else { return }
        let next = CaptureEngine(source: source)
        let sender = link.sender
        next.onFrame { sender.push($0) }
        if mode == .live {
            // The beep marks the start of reading for the reader and in the recording.
            next.onReadingStarted { AudioServicesPlaySystemSound(1113) }
        }
        do { try next.start() } catch {
            message = error.localizedDescription
            liveSource = nil
            return
        }
        engine = next
        poll = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func restartAfterFailure() {
        guard snapshot.failure != nil, !isRecording, !sealing else { return }
        stopEngine()
        startEngine()
    }

    // Pairing takes the camera away from the recorder. Switching tabs does
    // not finish a take, so recheck the engine itself before releasing it.
    func prepareToScanCode() -> Bool {
        guard !isRecording, !sealing, engine?.isRecording != true else { return false }
        stopEngine()
        return true
    }

    func leaveCapture() {
        // Immediately after Stop the last metering snapshot may still say
        // recording. Release the source while the writer finishes its save.
        if sealing || !isRecording { stopEngine() }
    }

    func stopEngine() {
        guard !waitingForUnlock else { return }
        poll?.cancel()
        poll = nil
        if !sealing {
            if let original = recording?.replacing { lastTake = original }
            recording = nil
        }
        // Leaving Capture can race the detached save before it claims the
        // recorder. Release the camera without cancelling that pending save.
        if sealing { engine?.stopSource() } else { engine?.stop() }
        engine = nil
        liveSource = nil
        snapshot = CaptureEngine.Snapshot()
    }

    private func tick() {
        guard let engine else { return }
        let next = engine.snapshot
        if next != snapshot { snapshot = next }
        if next.ended || next.failure != nil || waitingForUnlock, engine.isRecording, !sealing { stopTake() }
        if next.failure != nil && !waitingForUnlock {
            // The engine is frozen. Only an explicit restart can begin a new stream.
            poll?.cancel()
            poll = nil
        }
    }

    func record() { beginRecording(replacing: nil) }

    func retake() {
        guard canRetake, let reviewedTake else { return }
        beginRecording(replacing: reviewedTake)
    }

    private func beginRecording(replacing original: TakeSummary?) {
        guard let engine, let line = selectedLine, canRecord else { return }
        let number = currentLineNumber
        let take = original?.take ?? library.nextTake(line: number)
        let bundle = Bundle.main
        let app = CaptureManifest.App(
            name: "Face Capture",
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
        let configuration = TakeRecorder.Configuration(
            directory: library.directory, name: library.name(line: number, take: take),
            prompt: line.prompt(at: number),
            take: take, app: app, source: engine.source.info)
        do {
            try engine.beginTake(configuration)
            recording = Recording(captureId: configuration.captureId.uuidString, line: line, number: number,
                                  lineCount: lines.count, replacing: original)
            message = nil
            lastTake = nil
            snapshot = engine.snapshot
        } catch { message = error.localizedDescription }
    }

    func stopTake() {
        guard let engine, engine.isRecording, let recording, !sealing else { return }
        // Settling reopens the protected files to hash them. During an interruption
        // the engine has already frozen both streams. Keep the writer and poll
        // until iOS permits those reads, even if Stop is pressed a second time.
        guard protectedDataAvailable() else {
            waitingForUnlock = true
            return
        }
        waitingForUnlock = false
        let original = recording.replacing
        // Stopping during the countdown cancels a retake. There is no reading yet.
        if let original, case .neutral = engine.snapshot.phase {
            engine.cancelTake()
            self.recording = nil
            lastTake = original
            snapshot = engine.snapshot
            return
        }
        sealing = true
        let language = recording.line.language
        // Don't start a recognition permission prompt or a minute-long analysis
        // while the camera is unavailable. Save the partial voice and pose first.
        let wasInterrupted = engine.snapshot.failure != nil
        let wantWords = recogniseWords && !wasInterrupted
        // The replay is a tone, not a voice: it is reported as "no speech" without asking the recogniser,
        // so the built-in recording never raises a permission prompt.
        let live = mode == .live
        let library = library
        Task {
            let outcome: Result<TakeSummary, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let result = try engine.endTake { speech in
                        guard wantWords else { return nil }
                        return live ? WordRecogniser.words(in: speech, language: language)
                                    : WordTimings.resolve(.noSpeech, duration: WordTimings.duration(ofSpeech: speech))
                    }
                    TakeProtection.apply(to: result.bundle)
                    let saved = try library.summary(of: result.bundle)
                    if let original {
                        guard engine.snapshot.failure == nil else {
                            throw CaptureError("The original and the interrupted retake are both in Library.")
                        }
                        guard await self.stillSelected(recording) else {
                            throw CaptureError("The script changed during the retake. Both recordings are in the Library.")
                        }
                        try library.finishRetake(of: original, with: saved)
                    }
                    return .success(saved)
                } catch { return .failure(error) }
            }.value
            if self.engine === engine { snapshot = engine.snapshot }
            self.recording = nil
            sealing = false
            switch outcome {
            case .success(let take):
                lastTake = take
                message = wasInterrupted ? "Saved the partial take in Library." : nil
            case .failure(let error):
                if let original, takes.contains(original) { lastTake = original }
                message = error.localizedDescription
            }
            refreshTakes()
            if interrupted.contains(where: { $0.captureId == recording.captureId }) {
                message = "The take is on this iPhone. Open Library to finish saving it."
            }
        }
    }

    func recover(_ take: TakeSummary) async {
        guard canEditScript, interrupted.contains(take) else { return }
        sealing = true
        recoveringID = take.id
        recoveryError = nil
        defer {
            recoveringID = nil
            sealing = false
            refreshTakes()
        }
        let library = library
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                let saved = try library.recover(take)
                TakeProtection.apply(to: saved.url)
                return saved
            }.value
            message = nil
        } catch {
            recoveryError = error.localizedDescription
        }
    }

    func prepareShare(_ take: TakeSummary) async -> TakeSnapshot? {
        guard canManageTakes else { return nil }
        preparingID = take.id
        libraryError = nil
        defer { preparingID = nil }
        let library = library
        do {
            let job = Task.detached(priority: .userInitiated) { try library.snapshot(take) }
            return try await withTaskCancellationHandler {
                try await job.value
            } onCancel: { job.cancel() }
        } catch {
            if !Task.isCancelled { libraryError = error.localizedDescription }
            refreshTakes()
            return nil
        }
    }

    /// Only remove the list the user saw when they opened the confirmation.
    func delete(_ selection: [TakeSummary]) async {
        guard canManageTakes, !selection.isEmpty else { return }
        deleting = true
        libraryError = nil
        defer {
            deleting = false
            refreshTakes()
        }
        let library = library
        do {
            try await Task.detached(priority: .userInitiated) { try library.delete(selection) }.value
        } catch {
            libraryError = error.localizedDescription
        }
    }
}

/// Face and voice recordings are personal data: readable only while the phone is unlocked.
enum TakeProtection {
    static func apply(to url: URL) {
        let manager = FileManager.default
        try? manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        for name in (try? manager.contentsOfDirectory(atPath: url.path)) ?? [] {
            try? manager.setAttributes([.protectionKey: FileProtectionType.complete],
                                       ofItemAtPath: url.appendingPathComponent(name).path)
        }
    }
}
