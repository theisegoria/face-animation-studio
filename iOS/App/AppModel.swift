import SwiftUI
import AudioToolbox
import CompanionFormat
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
    private let defaults: UserDefaults
    private let scriptURL: URL

    var lines: [ScriptLine] { didSet { saveScript() } }
    var lineIndex: Int { didSet { defaults.set(lineIndex, forKey: "lineIndex") } }
    var takes = [TakeSummary]()
    private var countsByPrompt: [FaceCaptureStudio.Prompt: Int] = [:]
    var snapshot = CaptureEngine.Snapshot()
    var mode: Mode
    var lastTake: TakeSummary?
    var message: String?
    var sealing = false
    var firstRunDone: Bool { didSet { defaults.set(firstRunDone, forKey: "firstRunDone") } }
    /// 0 keeps the device's own audio rate.
    var preferredRate: Int { didSet { defaults.set(preferredRate, forKey: "preferredRate") } }
    var recogniseWords: Bool { didSet { defaults.set(recogniseWords, forKey: "recogniseWords") } }
    /// Handoff to the Mac. Off unless the owner turns it on: it needs both apps signed by one team.
    var continueOnMac: Bool { didSet { defaults.set(continueOnMac, forKey: "continueOnMac") } }
    let link: LinkModel

    private(set) var engine: CaptureEngine?
    private(set) var liveSource: LiveFaceSource?
    private var poll: Task<Void, Never>?
    private var replacing: TakeSummary?
    private var recordingLanguage: String?

    init(arguments: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard, link: LinkModel? = nil) {
        self.defaults = defaults
        self.link = link ?? LinkModel()
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        library = TakeLibrary(directory: documents.appendingPathComponent("Captures", isDirectory: true))
        scriptURL = documents.appendingPathComponent("script.json")
        if arguments.contains("-resetState") {
            for key in ["firstRunDone", "lineIndex", "preferredRate", "recogniseWords", "continueOnMac"] { defaults.removeObject(forKey: key) }
            self.link.revokeAll()
            try? FileManager.default.removeItem(at: scriptURL)
            _ = try? library.deleteAll()
        }
        if let data = try? Data(contentsOf: scriptURL), let saved = try? JSONDecoder().decode([ScriptLine].self, from: data) {
            lines = saved
        } else {
            lines = Self.defaultLines.map { ScriptLine(text: $0, language: Script.guess($0, default: "en")) }
        }
        lineIndex = defaults.integer(forKey: "lineIndex")
        firstRunDone = defaults.bool(forKey: "firstRunDone") || arguments.contains("-skipFirstRun")
        preferredRate = defaults.integer(forKey: "preferredRate")
        recogniseWords = defaults.object(forKey: "recogniseWords") as? Bool ?? true
        continueOnMac = defaults.bool(forKey: "continueOnMac")
        if arguments.contains("-replaySynthetic") { mode = .replay }
        else if DeviceFacts.tracksFaces { mode = .live }
        else { mode = .unavailable("This device cannot track faces with ARKit. You can still try the app with the built-in synthetic recording.") }
        if !lines.indices.contains(lineIndex) { lineIndex = 0 }
        try? FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true)
        TakeProtection.apply(to: library.directory)
        refreshTakes()
    }

    var currentLine: ScriptLine? { lines.indices.contains(lineIndex) ? lines[lineIndex] : lines.first }
    var currentLineNumber: Int { lines.isEmpty ? 0 : min(max(lineIndex, 0), lines.count - 1) + 1 }
    var isRecording: Bool { snapshot.phase != .idle }
    var canRecord: Bool { engine != nil && !sealing && currentLine != nil && snapshot.failure == nil && !snapshot.ended }
    var canRetake: Bool {
        guard canRecord, !isRecording, let line = currentLine, let lastTake, lastTake.take != nil else { return false }
        return lastTake.prompt == line.prompt(at: currentLineNumber)
    }

    func takeCount(line number: Int) -> Int {
        guard number > 0, number <= lines.count else { return 0 }
        return countsByPrompt[lines[number - 1].prompt(at: number), default: 0]
    }

    func refreshTakes() {
        takes = library.takes()
        countsByPrompt = takes.reduce(into: [:]) { $0[$1.prompt, default: 0] += 1 }
        if let lastTake, !takes.contains(lastTake) { self.lastTake = nil }
    }

    private func saveScript() {
        if let data = try? CaptureJSON.encode(lines) { try? data.write(to: scriptURL, options: [.atomic, .completeFileProtection]) }
        if lineIndex >= lines.count { lineIndex = max(0, lines.count - 1) }
    }

    func step(_ offset: Int) {
        guard !lines.isEmpty, !isRecording else { return }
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

    // Pairing takes the camera away from the recorder. Switching tabs does
    // not finish a take, so recheck the engine itself before releasing it.
    func prepareToScanCode() -> Bool {
        guard !isRecording, !sealing, engine?.isRecording != true else { return false }
        stopEngine()
        return true
    }

    func stopEngine() {
        poll?.cancel()
        poll = nil
        if let replacing { lastTake = replacing }
        replacing = nil
        recordingLanguage = nil
        engine?.stop()
        engine = nil
        liveSource = nil
        snapshot = CaptureEngine.Snapshot()
    }

    private func tick() {
        guard let engine else { return }
        let next = engine.snapshot
        if next != snapshot { snapshot = next }
        if next.ended, engine.isRecording, !sealing { stopTake() }
    }

    func record() { beginRecording(replacing: nil) }

    func retake() {
        guard canRetake, let lastTake else { return }
        beginRecording(replacing: lastTake)
    }

    private func beginRecording(replacing original: TakeSummary?) {
        guard let engine, let line = currentLine, canRecord, !isRecording else { return }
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
            replacing = original
            recordingLanguage = line.language
            message = nil
            lastTake = nil
            snapshot = engine.snapshot
        } catch { message = error.localizedDescription }
    }

    func stopTake() {
        guard let engine, engine.isRecording, !sealing else { return }
        // Stopping during the countdown cancels a retake. There is no reading yet.
        if let original = replacing, case .neutral = engine.snapshot.phase {
            engine.cancelTake()
            replacing = nil
            recordingLanguage = nil
            lastTake = original
            snapshot = engine.snapshot
            return
        }
        sealing = true
        let language = recordingLanguage ?? "en"
        let original = replacing
        replacing = nil
        recordingLanguage = nil
        let wantWords = recogniseWords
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
                        if let failure = engine.snapshot.failure { throw CaptureError(failure) }
                        try library.finishRetake(of: original, with: saved)
                    }
                    return .success(saved)
                } catch { return .failure(error) }
            }.value
            sealing = false
            switch outcome {
            case .success(let take):
                lastTake = take
                message = nil
            case .failure(let error):
                if let original, takes.contains(original) { lastTake = original }
                message = error.localizedDescription
            }
            refreshTakes()
        }
    }

    func delete(_ take: TakeSummary) {
        guard !sealing, !isRecording else { return }
        do { try library.delete(take) } catch { message = error.localizedDescription }
        if lastTake == take { lastTake = nil }
        refreshTakes()
    }

    func deleteAll() {
        guard !isRecording, !sealing else { return }
        do { try library.deleteAll() } catch { message = error.localizedDescription }
        lastTake = nil
        refreshTakes()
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
