import Foundation
import CompanionFormat

/// What a speech recogniser said about a take, before it becomes `words.json`.
public enum RecognitionOutcome: Sendable, Equatable {
    case words([WordTiming])
    /// The recogniser ran and heard no speech. The take gets an empty `words.json`.
    case noSpeech
    /// The recogniser could not run: no permission, no on-device model, an error. The take gets no file.
    case refused(String)
}

public enum WordTimings {
    /// The list for `words.json`, or nil when the file should be left out.
    /// Words are put in order, kept inside the take and given a confidence from 0 to 1.
    public static func resolve(_ outcome: RecognitionOutcome, duration: Double) -> [WordTiming]? {
        switch outcome {
        case .refused: return nil
        case .noSpeech: return []
        case .words(let raw):
            let limit = max(0, duration)
            return raw.compactMap { word -> WordTiming? in
                let text = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, word.start.isFinite, word.end.isFinite else { return nil }
                let start = min(limit, max(0, word.start))
                let end = min(limit, max(start, word.end))
                let confidence = word.confidence.isFinite ? min(1, max(0, word.confidence)) : 0
                return WordTiming(word: text, start: start, end: end, confidence: confidence)
            }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        }
    }

    /// Seconds of audio in a mono PCM16 WAV file, from its size alone.
    public static func duration(ofSpeech url: URL, sampleRate: Double = 24_000) -> Double {
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0
        return Double(max(0, bytes - WAV.headerBytes)) / 2 / sampleRate
    }
}
