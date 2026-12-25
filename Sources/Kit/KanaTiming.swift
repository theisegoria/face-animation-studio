import Foundation

/// Japanese kana readings with supplied timing become an NPCVoice-shaped line.
/// Nothing here reads, analyses or produces audio. Write the reading as it is
/// spoken: the particles は and へ stay "ha" and "he" unless written わ and え.
public enum KanaTiming {
    public enum Timing: Sendable, Equatable {
        /// Whole line in seconds. Morae share the speech time equally.
        case duration(Double)
        /// Seconds per mora.
        case mora(Double)
        /// One end time in seconds for every unit from `units(_:)`, pauses included.
        case ends([Double])
    }

    public struct Unit: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case regular, sokuon, nasal, long, comma, sentence }
        public internal(set) var kana: String
        public internal(set) var accented = false
        var kind: Kind
        var consonant = ""
        var glide = false
        var vowel: Character?
        public var isPause: Bool { kind == .comma || kind == .sentence }
        /// Relative length used by `.duration` and `.mora`.
        public var morae: Double {
            switch kind {
            case .comma: KanaTiming.commaMorae
            case .sentence: KanaTiming.sentenceMorae
            default: 1
            }
        }
    }

    public static let commaMorae = 2.0
    public static let sentenceMorae = 4.0
    /// A contact shorter than one 60 Hz frame could fall between samples.
    public static let minimumMora = 0.040

    private typealias Sound = (phoneme: String, viseme: String, weight: Double)
    private static let vowels: [Character: Sound] = [
        "a": ("AA","aa",1), "i": ("IY","ih",1), "u": ("UW","ou",0.7), "e": ("EH","E",1), "o": ("OW","oh",1)
    ]
    // ふ is a bilabial fricative, so PH never asks for the labiodental F/V contact.
    // ら行 is an alveolar tap and uses the DD shape, not the rounded English RR.
    private static let consonants: [String: Sound] = [
        "k": ("K","kk",1), "g": ("G","kk",1), "s": ("S","SS",1), "sh": ("SH","CH",1), "z": ("Z","SS",1),
        "j": ("JH","CH",1), "t": ("T","DD",1), "ch": ("CH","CH",1), "ts": ("TS","SS",1), "d": ("D","DD",1),
        "n": ("N","DD",1), "b": ("B","PP",1), "p": ("P","PP",1), "m": ("M","PP",1), "r": ("R","DD",0.8),
        "y": ("Y","Y",1), "w": ("W","ou",0.8), "f": ("PH","ou",0.9)
    ]
    private static let table: [Character: (String, Character)] = {
        var map = [Character: (String, Character)]()
        let rows: [(String, String)] = [
            ("","あいうえお"), ("k","かきくけこ"), ("g","がぎぐげご"), ("s","さしすせそ"), ("z","ざじずぜぞ"),
            ("t","たちつてと"), ("d","だぢづでど"), ("n","なにぬねの"), ("h","はひふへほ"), ("b","ばびぶべぼ"),
            ("p","ぱぴぷぺぽ"), ("m","まみむめも"), ("r","らりるれろ")
        ]
        let order = Array("aiueo")
        for (consonant, kana) in rows {
            for (i, k) in kana.enumerated() { map[k] = (consonant, order[i]) }
        }
        for (k, c, v) in [("し","sh","i"), ("じ","j","i"), ("ぢ","j","i"), ("ち","ch","i"), ("つ","ts","u"),
                          ("づ","z","u"), ("ふ","f","u"), ("や","y","a"), ("ゆ","y","u"), ("よ","y","o"),
                          ("わ","w","a"), ("ゐ","","i"), ("ゑ","","e"), ("を","","o"), ("ゔ","b","u")] {
            map[Character(k)] = (c, Character(v))
        }
        return map
    }()
    private static let smallGlides: [Character: Character] = ["ゃ": "a", "ゅ": "u", "ょ": "o"]
    private static let smallVowels: [Character: Character] = ["ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o", "ゎ": "a"]
    private static let fullSize: [Character: Character] = [
        "ゃ": "や", "ゅ": "ゆ", "ょ": "よ", "ぁ": "あ", "ぃ": "い", "ぅ": "う", "ぇ": "え", "ぉ": "お", "ゎ": "わ"
    ]

    /// Split a hiragana or katakana reading into morae and pauses. Spaces and line
    /// breaks are ignored. `、` gives a short pause and `。！？` a sentence pause.
    /// An apostrophe after a mora marks the accent nucleus. Pauses at either end
    /// of the text are dropped: use the lead and tail times instead.
    public static func units(_ text: String) throws -> [Unit] {
        guard text.utf8.count <= 65_536 else { throw StudioError("Use at most 64 KiB of kana.") }
        var out = [Unit]()
        var position = 0
        func lastVowel() -> Character? {
            guard let last = out.last, last.kind == .regular || last.kind == .long else { return nil }
            return last.vowel
        }
        for original in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            position += 1
            var scalar = original
            if (0x30A1...0x30F6).contains(scalar.value), let hiragana = Unicode.Scalar(scalar.value - 0x60) {
                scalar = hiragana
            }
            if scalar.properties.isWhitespace || scalar == "・" { continue }
            var c = Character(scalar)
            if smallGlides[c] != nil || smallVowels[c] != nil {
                if let last = out.indices.last, out[last].kind == .regular, let base = out[last].vowel {
                    if let vowel = smallGlides[c] {
                        out[last].kana.append(c)
                        out[last].vowel = vowel
                        if out[last].consonant.isEmpty { out[last].consonant = "y" }
                        else if !["sh","ch","j","y"].contains(out[last].consonant) { out[last].glide = true }
                        continue
                    }
                    if let vowel = smallVowels[c], vowel != base {
                        out[last].kana.append(c)
                        out[last].vowel = vowel
                        if out[last].consonant.isEmpty, base == "u" { out[last].consonant = "w" }
                        continue
                    }
                    out.append(Unit(kana: String(c), kind: .long, vowel: base))
                    continue
                }
                c = fullSize[c] ?? c
            }
            switch c {
            case "'", "’":
                guard let last = out.indices.last, lastVowel() != nil else {
                    throw StudioError("An accent mark must follow a mora with a vowel (character \(position)).")
                }
                out[last].accented = true
            case "、", ",", "，":
                if let last = out.last, !last.isPause { out.append(Unit(kana: "、", kind: .comma)) }
            case "。", ".", "．", "！", "!", "？", "?", "…":
                guard let last = out.indices.last else { continue }
                if out[last].kind == .comma { out[last] = Unit(kana: "。", kind: .sentence) }
                else if out[last].kind != .sentence { out.append(Unit(kana: "。", kind: .sentence)) }
            case "っ":
                out.append(Unit(kana: "っ", kind: .sokuon))
            case "ん":
                out.append(Unit(kana: "ん", kind: .nasal))
            case "ー", "〜", "～":
                guard let vowel = lastVowel() else {
                    throw StudioError("A long-vowel mark must follow a mora with a vowel (character \(position)).")
                }
                out.append(Unit(kana: "ー", kind: .long, vowel: vowel))
            default:
                guard let (consonant, vowel) = table[c] else {
                    throw StudioError("Use hiragana or katakana readings. Unsupported character “\(original)” at position \(position).")
                }
                out.append(Unit(kana: String(c), kind: .regular, consonant: consonant, vowel: vowel))
            }
        }
        while out.last?.isPause == true { out.removeLast() }
        guard !out.isEmpty else { throw StudioError("The kana reading has no morae.") }
        guard out.count <= 20_000 else { throw StudioError("Use at most 20,000 morae and pauses.") }
        return out
    }

    /// Encode `speech-info.json` bytes that `bake`, the editor and `FaceStream` chunks accept.
    public static func line(kana text: String, timing: Timing, lead: Double = 0, tail: Double = 0) throws -> Data {
        let list = try units(text)
        guard lead.isFinite, tail.isFinite, (0...10).contains(lead), (0...10).contains(tail) else {
            throw StudioError("Use lead and tail silences of 0–10 seconds.")
        }
        func us(_ seconds: Double) -> Int { Int((seconds * 1_000_000).rounded()) }
        let first = us(lead)
        var cumulative = [0.0]
        for unit in list { cumulative.append(cumulative[cumulative.count-1] + unit.morae) }
        var bounds = [first]
        switch timing {
        case .duration(let seconds):
            guard seconds.isFinite, (0.001...600).contains(seconds) else {
                throw StudioError("Use a line duration of 1 ms to 10 minutes.")
            }
            let usable = us(seconds) - first - us(tail)
            guard usable > 0 else { throw StudioError("The lead and tail silences leave no time for speech.") }
            let total = cumulative[list.count]
            for k in 1...list.count { bounds.append(first + Int((Double(usable) * (cumulative[k]/total)).rounded())) }
        case .mora(let seconds):
            guard seconds.isFinite, (minimumMora...2).contains(seconds) else {
                throw StudioError("Use 0.04–2 seconds per mora.")
            }
            for k in 1...list.count { bounds.append(first + Int((seconds * 1_000_000 * cumulative[k]).rounded())) }
        case .ends(let ends):
            guard ends.count == list.count else {
                throw StudioError("Supply \(list.count) end times, one per mora or pause. Found \(ends.count).")
            }
            guard ends.allSatisfy({ $0.isFinite && (0...600).contains($0) }) else {
                throw StudioError("Use end times in 0–600 seconds.")
            }
            bounds += ends.map(us)
        }
        let end = bounds[list.count] + us(tail)
        guard (1_000...600_000_000).contains(end) else { throw StudioError("Use a line duration of 1 ms to 10 minutes.") }
        for (i, unit) in list.enumerated() {
            let length = bounds[i+1] - bounds[i]
            guard length > 0 else { throw StudioError("End times must increase after the lead silence.") }
            guard unit.isPause || length >= us(minimumMora) else {
                throw StudioError("Each mora needs at least 40 ms. “\(unit.kana)” has \(length/1000) ms.")
            }
        }

        var visemes = [Segment](), phones = [Phoneme]()
        func add(_ sound: Sound, _ a: Int, _ b: Int, _ source: String, stress: Bool = false) {
            guard b > a else { return }
            let start = Double(a)/1_000_000, finish = Double(b)/1_000_000
            visemes.append(Segment(viseme: sound.viseme, start: start, end: finish, weight: sound.weight))
            phones.append(Phoneme(phoneme: sound.phoneme, start: start, end: finish,
                                  stress: stress ? "primary" : "unstressed", source: source))
        }
        func onset(after i: Int) -> String? {
            guard i + 1 < list.count, list[i+1].kind == .regular else { return nil }
            return list[i+1].consonant
        }
        if first > 0 { add(("sil","sil",1), 0, first, "sil") }
        for (i, unit) in list.enumerated() {
            let a = bounds[i], b = bounds[i+1]
            switch unit.kind {
            case .comma: add(("pau","sil",1), a, b, unit.kana)
            case .sentence: add(("sil","sil",1), a, b, unit.kana)
            case .sokuon:
                // The mora holds the closure or friction of the consonant that follows.
                if let key = onset(after: i), let hold = consonants[key], key != "y", key != "w" {
                    add(hold, a, b, unit.kana)
                } else { add(("Q","sil",1), a, b, unit.kana) }
            case .nasal:
                // The moraic nasal takes the place of articulation of the next consonant.
                switch onset(after: i) {
                case "p", "b", "m": add(("M","PP",1), a, b, unit.kana)
                case "k", "g": add(("NG","kk",1), a, b, unit.kana)
                case "t", "d", "n", "r", "z", "j", "ch", "ts", "s", "sh": add(("NN","DD",1), a, b, unit.kana)
                default: add(("NN","kk",0.6), a, b, unit.kana)
                }
            case .long:
                if let vowel = unit.vowel, let sound = vowels[vowel] { add(sound, a, b, unit.kana, stress: unit.accented) }
            case .regular:
                guard let key = unit.vowel, let vowel = vowels[key] else { continue }
                let length = b - a
                var cursor = a
                if unit.consonant == "h" {
                    // No oral constriction: the mouth already takes the vowel shape.
                    let split = a + min(length * 45/100, 80_000)
                    add(("HH", vowel.viseme, vowel.weight * 0.5), a, split, unit.kana)
                    cursor = split
                } else if let consonant = consonants[unit.consonant] {
                    let split = a + min(length * 45/100, 80_000)
                    add(consonant, a, split, unit.kana)
                    cursor = split
                }
                if unit.glide, let glide = consonants["y"] {
                    let split = cursor + min(length * 20/100, 40_000)
                    add(glide, cursor, split, unit.kana)
                    cursor = split
                }
                add(vowel, cursor, b, unit.kana, stress: unit.accented)
            }
        }
        if end > bounds[list.count] { add(("sil","sil",1), bounds[list.count], end, "sil") }

        struct Line: Encodable {
            let duration: Double
            let language: String
            let phonemes: String
            let visemes: [Segment]
            let phonemeTrack: [Phoneme]
        }
        let result = Line(duration: Double(end)/1_000_000, language: "ja",
                          phonemes: phones.map(\.phoneme).joined(separator: " "),
                          visemes: visemes, phonemeTrack: phones)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(result)
        try JSONDecoder().decode(Speech.self, from: data).validate()
        return data
    }

    public static let usage = "kana <reading.txt> (--duration <seconds> | --mora <seconds> | --ends <ends.json>) [--lead <seconds>] [--tail <seconds>] --out <speech-info.json>"

    static func command(_ args: [String]) throws -> String {
        guard args.count >= 6, args.count.isMultiple(of: 2), args[args.count-2] == "--out" else {
            throw StudioError(Engine.help)
        }
        let text = try String(contentsOf: URL(fileURLWithPath: args[1]), encoding: .utf8)
        var timing: Timing?
        var lead = 0.0, tail = 0.0
        for i in stride(from: 2, to: args.count-2, by: 2) {
            let value = args[i+1]
            switch args[i] {
            case "--duration" where timing == nil:
                guard let seconds = Double(value) else { throw StudioError(Engine.help) }
                timing = .duration(seconds)
            case "--mora" where timing == nil:
                guard let seconds = Double(value) else { throw StudioError(Engine.help) }
                timing = .mora(seconds)
            case "--ends" where timing == nil:
                let bytes = try Data(contentsOf: URL(fileURLWithPath: value))
                timing = .ends(try JSONDecoder().decode([Double].self, from: bytes))
            case "--lead":
                guard let seconds = Double(value) else { throw StudioError(Engine.help) }
                lead = seconds
            case "--tail":
                guard let seconds = Double(value) else { throw StudioError(Engine.help) }
                tail = seconds
            default: throw StudioError(Engine.help)
            }
        }
        guard let timing else { throw StudioError("Choose one of --duration, --mora or --ends.") }
        let output = URL(fileURLWithPath: args[args.count-1])
        guard output.pathExtension.lowercased() == "json" else { throw StudioError("Choose a .json file for speech timing.") }
        let data = try line(kana: text, timing: timing, lead: lead, tail: tail)
        try data.write(to: output, options: .atomic)
        let list = try units(text)
        let pauses = list.filter(\.isPause).count
        let seconds = try JSONDecoder().decode(Speech.self, from: data).duration
        return "Wrote \(list.count - pauses) morae and \(pauses) pauses over \(String(format: "%.3f", seconds)) s to \(output.lastPathComponent)."
    }
}
