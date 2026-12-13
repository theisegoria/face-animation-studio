import Foundation
import AVFoundation
import Speech
import CompanionFormat
import FaceCaptureCore

/// Word timings for a take, found on this iPhone. Nothing is sent to a server:
/// the new analyzer is used only when its model is already installed, and the older
/// recogniser only when it can work on the device.
enum WordRecogniser {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = RecognitionOutcome.refused("Recognition did not finish in time.")
        var value: RecognitionOutcome {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// Blocks until recognition ends, for at most a minute. Call it off the main thread.
    static func words(in speech: URL, language: String) -> [WordTiming]? {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .userInitiated) {
            box.value = await outcome(speech: speech, language: language)
            done.signal()
        }
        if done.wait(timeout: .now() + 60) == .timedOut { task.cancel() }
        return WordTimings.resolve(box.value, duration: WordTimings.duration(ofSpeech: speech))
    }

    static func outcome(speech: URL, language: String) async -> RecognitionOutcome {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { return .refused("Speech recognition is not allowed for this app.") }
        let locale = Locale(identifier: Script.locale(for: language))
        if let result = await analyzer(speech: speech, locale: locale) { return result }
        return await legacy(speech: speech, locale: locale)
    }

    /// SpeechAnalyzer with a time-indexed transcriber. Nil when its model for the locale is not on the phone.
    private static func analyzer(speech: URL, locale: Locale) async -> RecognitionOutcome? {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        // Installing the model would be a download. That is the user's choice in Settings, not this app's.
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else { return nil }
        do {
            let file = try AVAudioFile(forReading: speech)
            let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [transcriber], finishAfterFile: true)
            var words = [WordTiming]()
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    words.append(WordTiming(word: String(result.text[run.range].characters),
                                            start: range.start.seconds, end: range.end.seconds,
                                            confidence: run.transcriptionConfidence ?? 1))
                }
            }
            _ = analyzer
            return words.isEmpty ? .noSpeech : .words(words)
        } catch { return nil }
    }

    private static func legacy(speech: URL, locale: Locale) async -> RecognitionOutcome {
        guard let recogniser = SFSpeechRecognizer(locale: locale), recogniser.isAvailable,
              recogniser.supportsOnDeviceRecognition else {
            return .refused("On-device recognition is not available for \(locale.identifier).")
        }
        let request = SFSpeechURLRecognitionRequest(url: speech)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return await withCheckedContinuation { continuation in
            let once = Once()
            recogniser.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let words = result.bestTranscription.segments.map {
                        WordTiming(word: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration,
                                   confidence: Double($0.confidence))
                    }
                    if once.claim() { continuation.resume(returning: words.isEmpty ? .noSpeech : .words(words)) }
                } else if let error {
                    let code = (error as NSError).code
                    // 1110 and 203 are the recogniser's "no speech detected" answers.
                    let silent = (error as NSError).domain == "kAFAssistantErrorDomain" && [1110, 203].contains(code)
                    if once.claim() { continuation.resume(returning: silent ? .noSpeech : .refused(error.localizedDescription)) }
                }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }
}
