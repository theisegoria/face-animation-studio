import Foundation
import NaturalLanguage

public struct EmotionText: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var text: String
    public init(_ text: String, enabled: Bool = true) { self.text = text; self.enabled = enabled }

    func validate() throws {
        guard text.utf8.count <= 65_536 else { throw StudioError("Use at most 64 KiB of line text.") }
    }
}

public struct EmotionLexicon: Codable, Sendable, Equatable {
    public var intensifiers: [String]
    public var softeners: [String]

    public init(intensifiers: [String] = ["really","very","absolutely","extremely"],
                softeners: [String] = ["not","never","barely","hardly"]) {
        self.intensifiers = intensifiers
        self.softeners = softeners
    }

    /// Japanese entries are matched against word tokens, so particles inside longer words never count.
    public static let japanese = EmotionLexicon(intensifiers: ["とても","本当に","すごく","非常に"],
                                                softeners: ["ない","あまり","全然","少し"])
    /// The built-in list used while a label has no custom words.
    public static func standard(for language: String?) -> EmotionLexicon {
        language == "ja" ? japanese : EmotionLexicon()
    }

    /// Whole-word matches of each list. English splits on non-letters. Japanese has no
    /// spaces, so an entry must equal one word token or a run of consecutive tokens.
    static func hits(in sentence: String, language: String?, intensifiers: Set<String>,
                     softeners: Set<String>) -> (up: Bool, down: Bool) {
        guard language == "ja" else {
            let words = Set(sentence.lowercased().split(whereSeparator:{ !$0.isLetter }).map(String.init))
            return (!words.isDisjoint(with:intensifiers), !words.isDisjoint(with:softeners))
        }
        let text = sentence.lowercased()
        let tokenizer = NLTokenizer(unit:.word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = text
        let tokens = tokenizer.tokens(for:text.startIndex..<text.endIndex)
        func found(_ entries: Set<String>) -> Bool {
            for i in tokens.indices {
                for j in i..<min(tokens.count,i+8)
                where entries.contains(String(text[tokens[i].lowerBound..<tokens[j].upperBound])) { return true }
            }
            return false
        }
        return (found(intensifiers), found(softeners))
    }

    func validate() throws {
        let words = intensifiers + softeners
        guard words.count <= 128, words.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 96 }) else {
            throw StudioError("Use at most 128 short words per emotion.")
        }
    }
}

/// These raw values are the source codes in FTRK v3. They never include the text.
public struct EmotionSegment: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable, CaseIterable {
        case sentiment, sentimentAndLexicon, missingText, missingAlignment, unsupportedLanguage, scoreUnavailable
        var code: UInt32 { UInt32(Self.allCases.firstIndex(of:self)!) }
    }
    public let start: Double
    public let end: Double
    public let multiplier: Float
    public let source: Source

    static func validate(_ records: [Self], duration: Int) throws {
        guard (1...256).contains(records.count) else { throw StudioError("Invalid sentence count.") }
        var previous = 0
        for r in records {
            guard r.start.isFinite, r.end.isFinite, r.start >= 0, r.end <= 600, r.end > r.start,
                  (0.5...1.5).contains(r.multiplier), r.source.code < 2 || r.multiplier == 1 else {
                throw StudioError("Invalid emotion arc.")
            }
            let first = Int((r.start*1e6).rounded()), last = Int((r.end*1e6).rounded())
            guard first >= previous, last > first, last <= duration else { throw StudioError("Invalid emotion timing.") }
            previous = last
        }
    }

    /// Each spoken group is delimited by an explicit pause or a gap of at least 100 ms.
    /// If the text has a different number of sentences we decline to guess alignment.
    static func analyse(_ project: Project, line: Speech, label: String) throws -> [Self]? {
        guard let input = project.emotionText, input.enabled else { return nil }
        try input.validate()
        let duration = Int((line.duration*1e6).rounded())
        func flat(_ source: Source) -> [Self] {
            [Self(start:0,end:Double(duration)/1e6,multiplier:1,source:source)]
        }
        let text = input.text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return flat(.missingText) }
        let language: NLLanguage = project.language == "ja" ? .japanese : .english
        let tokenizer = NLTokenizer(unit:.sentence)
        tokenizer.setLanguage(language)
        var sentences = [String]()
        for row in text.split(whereSeparator:\.isNewline) {
            let value = String(row)
            tokenizer.string = value
            for range in tokenizer.tokens(for:value.startIndex..<value.endIndex) {
                let sentence = value[range].trimmingCharacters(in:.whitespacesAndNewlines)
                if !sentence.isEmpty { sentences.append(sentence) }
                guard sentences.count <= 256 else { throw StudioError("Use at most 256 sentences.") }
            }
        }
        guard !sentences.isEmpty else { return flat(.missingText) }
        var spans = [(start:Int,end:Int)]()
        var paused = true
        for phone in line.phonemeTrack {
            if ["sil","sp","pause"].contains(phone.phoneme.lowercased()) {
                paused = true
                continue
            }
            let start = max(0,Int((phone.start*1e6).rounded()))
            let end = min(duration,Int((phone.end*1e6).rounded()))
            guard end > start else { continue }
            if paused || spans.isEmpty || start-spans.last!.end >= 100_000 {
                spans.append((start,end))
            } else { spans[spans.count-1].end = end }
            paused = false
        }
        guard spans.count == sentences.count else { return flat(.missingAlignment) }

        // On some SDK installations only the paragraph scheme is available. Give it
        // exactly one already-segmented sentence, never the surrounding dialogue.
        let unit: NLTokenUnit = NLTagger.availableTagSchemes(for:.sentence,language:language)
            .contains(.sentimentScore) ? .sentence : .paragraph
        let available = NLTagger.availableTagSchemes(for:unit,language:language).contains(.sentimentScore)
        let tagger = NLTagger(tagSchemes:[.sentimentScore])
        let lexicon = project.emotionLexicons?[label] ?? .standard(for:project.language)
        let positive = Set(lexicon.intensifiers.map { $0.lowercased() })
        let negative = Set(lexicon.softeners.map { $0.lowercased() })
        var result = [Self]()
        for (sentence,span) in zip(sentences,spans) {
            try Task.checkCancellation()
            var source: Source = available ? .scoreUnavailable : .unsupportedLanguage
            var multiplier: Float = 1
            if available {
                tagger.string = sentence
                tagger.setLanguage(language,range:sentence.startIndex..<sentence.endIndex)
                let tag = tagger.tag(at:sentence.startIndex,unit:unit,scheme:.sentimentScore).0
                if let raw = tag?.rawValue, let score = Float(raw), (-1...1).contains(score) {
                    let (up,down) = EmotionLexicon.hits(in:sentence,language:project.language,
                                                        intensifiers:positive,softeners:negative)
                    let sign: Float
                    switch label {
                    case "happy": sign = score
                    case "sad","fear","angry","disgust","contempt","pain","fatigue": sign = -score
                    default: sign = abs(score)
                    }
                    // An explicit softener takes precedence when both classes occur.
                    multiplier = 1 + 0.2*sign + (down ? -0.25 : up ? 0.25 : 0)
                    source = up || down ? .sentimentAndLexicon : .sentiment
                }
            }
            result.append(Self(start:Double(span.start)/1e6,end:Double(span.end)/1e6,
                               multiplier:multiplier,source:source))
        }
        try validate(result,duration:duration)
        return result
    }

    static func gain(_ segments: [Self],at t: Double) -> Float {
        for i in segments.indices.dropFirst() {
            let prior = segments[i-1], current = segments[i]
            let centre = (prior.end+current.start)/2
            let width = min(0.10,(current.end-current.start)*0.5,(prior.end-prior.start)*0.5)
            if t <= centre-width { return prior.multiplier }
            if t < centre+width {
                let u = Float((t-centre+width)/(2*width))
                return prior.multiplier + (current.multiplier-prior.multiplier)*u*u*(3-2*u)
            }
        }
        return segments.last?.multiplier ?? 1
    }
}

extension Project {
    public func validateArc() throws {
        try emotionText?.validate()
        try FaceStyle(project:self).validate()
    }
}
