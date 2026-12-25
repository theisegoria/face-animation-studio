import Foundation
import Testing
@testable import StudioKit

private func speech(_ kana: String, _ timing: KanaTiming.Timing, lead: Double = 0, tail: Double = 0) throws -> Speech {
    try JSONDecoder().decode(Speech.self, from: KanaTiming.line(kana: kana, timing: timing, lead: lead, tail: tail))
}

private func phonemes(_ kana: String) throws -> [String] {
    try speech(kana, .mora(0.15)).phonemeTrack.map(\.phoneme)
}

@Test func kanaMoraeShareTimeEquallyAndRejectBadInput() throws {
    let units = try KanaTiming.units("こんにちわ、 みな'さん。\nいっぱい たべましょ'う。")
    #expect(units.count == 20 && units.filter(\.isPause).count == 2)
    #expect(units.map(\.kana).joined() == "こんにちわ、みなさん。いっぱいたべましょう")
    #expect(units.filter(\.accented).map(\.kana) == ["な","しょ"])
    #expect(try KanaTiming.units("コンニチワ、ミナ'サン。イッパイ タベマショ'ウ") == units)
    // Decomposed voiced marks compose to the same morae.
    #expect(try KanaTiming.units("か\u{3099}き\u{3099}") == KanaTiming.units("がぎ"))

    let line = try speech("かきくけこ、さしすせそ。たちつてと", .duration(3), lead: 0.2, tail: 0.3)
    #expect(line.duration == 3)
    #expect(line.phonemeTrack.first?.phoneme == "sil" && line.phonemeTrack.first?.end == 0.2)
    #expect(line.phonemeTrack.last?.phoneme == "sil" && line.phonemeTrack.last?.start == 2.7)
    // 15 morae, a two-mora comma and a four-mora sentence pause share 2.5 s.
    var starts = [String: Double](), ends = [String: Double]()
    for p in line.phonemeTrack where p.source != "sil" {
        starts[p.source] = min(starts[p.source] ?? .infinity, p.start)
        ends[p.source] = max(ends[p.source] ?? 0, p.end)
    }
    let mora = 2.5 / 21
    for kana in "かきくけこさしすせそたちつてと".map(String.init) {
        #expect(abs(ends[kana]! - starts[kana]! - mora) < 0.000002)
    }
    #expect(abs(ends["、"]! - starts["、"]! - 2 * mora) < 0.000002)
    #expect(abs(ends["。"]! - starts["。"]! - 4 * mora) < 0.000002)
    #expect(line.visemes.count == line.phonemeTrack.count)
    for (v, p) in zip(line.visemes, line.phonemeTrack) { #expect(v.start == p.start && v.end == p.end) }
    #expect(line.phonemeTrack.first { $0.source == "、" }?.phoneme == "pau")
    #expect(line.phonemeTrack.first { $0.source == "。" }?.phoneme == "sil")

    let fixed = try speech("あい", .mora(0.25))
    #expect(fixed.duration == 0.5 && fixed.phonemeTrack.map(\.end) == [0.25, 0.5])
    let aligned = try speech("あ、い", .ends([0.11, 0.4, 0.62]), lead: 0.05, tail: 0.1)
    #expect(aligned.phonemeTrack.map(\.start) == [0, 0.05, 0.11, 0.4, 0.62])
    #expect(aligned.duration == 0.72)

    #expect(throws: StudioError.self) { try KanaTiming.units("漢字") }
    #expect(throws: StudioError.self) { try KanaTiming.units("hello") }
    #expect(throws: StudioError.self) { try KanaTiming.units("。、") }
    #expect(throws: StudioError.self) { try KanaTiming.units("ーあ") }
    #expect(throws: StudioError.self) { try KanaTiming.units("'あ") }
    #expect(throws: StudioError.self) { try KanaTiming.units("ん'") }
    #expect(throws: StudioError.self) { try speech("あいうえお", .duration(0.15)) }
    #expect(throws: StudioError.self) { try speech("あい", .mora(0.03)) }
    #expect(throws: StudioError.self) { try speech("あい", .ends([0.2])) }
    #expect(throws: StudioError.self) { try speech("あい", .ends([0.2, 0.2])) }
    #expect(throws: StudioError.self) { try speech("あい", .ends([0.2, 0.5]), lead: 0.3) }
    #expect(throws: StudioError.self) { try speech("あ", .duration(1), lead: 0.6, tail: 0.5) }
    #expect(throws: StudioError.self) { try speech("あ", .duration(.nan)) }
}

@Test func kanaSoundsFollowJapaneseArticulation() throws {
    #expect(try phonemes("あいうえお") == ["AA","IY","UW","EH","OW"])
    // The moraic nasal takes the following place of articulation.
    #expect(try phonemes("さんぽ") == ["S","AA","M","P","OW"])
    #expect(try phonemes("ほんと") == ["HH","OW","NN","T","OW"])
    #expect(try phonemes("さんか") == ["S","AA","NG","K","AA"])
    #expect(try speech("ほん", .mora(0.15)).visemes.last?.viseme == "kk")
    // A geminate holds the next consonant for one whole mora.
    let full = try speech("いっぱい", .mora(0.15))
    #expect(full.phonemeTrack.map(\.phoneme) == ["IY","P","P","AA","IY"])
    #expect(full.phonemeTrack[1].start == 0.15 && full.phonemeTrack[1].end == 0.3)
    #expect(full.visemes[1].viseme == "PP" && full.visemes[2].viseme == "PP")
    #expect(try phonemes("あっ") == ["AA","Q"])
    #expect(try phonemes("ざっし") == ["Z","AA","SH","SH","IY"])
    // Small kana build palatalised and borrowed morae without adding a mora.
    #expect(try phonemes("きゃ") == ["K","Y","AA"])
    #expect(try phonemes("しゃちょう") == ["SH","AA","CH","OW","UW"])
    #expect(try phonemes("ふぁてぃうぃ") == ["PH","AA","T","IY","W","IY"])
    #expect(try phonemes("ヴァ") == ["B","AA"])
    #expect(try KanaTiming.units("きゃあぁ").count == 3)
    #expect(try phonemes("おーい") == ["OW","OW","IY"])
    #expect(try phonemes("らりるれろ").filter { $0 == "R" }.count == 5)
    // ふ is bilabial and ら行 is a tap: neither the F/V contact nor the rounded R is used.
    let every = "あいうえおかきくけこがぎぐげごさしすせそざじずぜぞたちつてとだぢづでどなにぬねのはひふへほ"
        + "ばびぶべぼぱぴぷぺぽまみむめもやゆよらりるれろわをんゔきゃしゅちょにゃひゅみょりゃぎゅじょびゃぴゅっぱあー"
    let all = try speech(every, .mora(0.12))
    #expect(Set(all.visemes.map(\.viseme)).isDisjoint(with: ["FF","RR","TH"]))
    #expect(Set(all.phonemeTrack.map(\.phoneme)).isDisjoint(with: ["F","V"]))
    #expect(all.visemes.allSatisfy { Speech.tokens.contains($0.viseme) && (0...1).contains($0.weight) })
    let accent = try speech("みな'さん", .mora(0.15)).phonemeTrack
    #expect(accent.filter { $0.stress == "primary" }.map(\.phoneme) == ["AA"])
    #expect(accent.first { $0.stress == "primary" }?.source == "な")
}

@Test func japaneseContactsCloseAtEveryTempoAndExpression() throws {
    let reading = "まみむめも、ばびぶべぼ、ぱぴぷぺぽ。みゃびゅぴょ、いっぱい、さんぽ、しんぶん、ふね、ふぁん"
    var contacts = 0, frames = 0, shortest = Int.max
    for mora in [0.04, 0.07, 0.12, 0.2] {
        var p = Project()
        p.language = "ja"
        p.input = try KanaTiming.line(kana: reading, timing: .mora(mora), lead: 0.1, tail: 0.1)
        p["jaw"] = 2
        p["lip"] = 2
        for emotion in Engine.emotions.indices {
            p["emotion"] = Double(emotion)
            p["intensity"] = 1
            let driver = try Performer(p)
            var hits = [Int](repeating: 0, count: driver.speech.phonemeTrack.count)
            for frame in 0..<driver.count {
                let t = min(Double(frame)/60, driver.speech.duration)
                guard let i = driver.speech.phonemeTrack.firstIndex(where: { $0.start <= t && t < $0.end }) else { continue }
                let phone = driver.speech.phonemeTrack[i], pose = driver.pose(at: t)
                if ["P","B","M"].contains(phone.phoneme) {
                    hits[i] += 1
                    #expect(pose[.mouthClose] == 1 && pose[.jawOpen] == 0 && pose[.tongueOut] == 0)
                    #expect(pose[.mouthPressLeft] == 0.85 && pose[.mouthPressRight] == 0.85)
                }
                // No Japanese mora asks for the labiodental roll.
                #expect(pose[.mouthRollLower] == 0)
                if phone.phoneme == "PH" { #expect(pose[.mouthClose] < 1) }
            }
            for (i, phone) in driver.speech.phonemeTrack.enumerated() where ["P","B","M"].contains(phone.phoneme) {
                contacts += 1
                frames += hits[i]
                shortest = min(shortest, hits[i])
            }
        }
    }
    print("Japanese contacts \(contacts) checked, \(frames) closed frames, fewest frames in one contact \(shortest)")
    #expect(contacts == 4 * 12 * 24 && shortest >= 1)
}

@Test func japaneseJawArcFollowsEachMora() throws {
    var p = Project()
    p.language = "ja"
    p["emotion"] = 0
    p.input = try KanaTiming.line(kana: "ぱぱぱぱぱぱ", timing: .mora(0.15), tail: 0.2)
    let driver = try Performer(p)
    let jaw = (0..<driver.count).map { driver.pose(at: Double($0)/60)[.jawOpen] }
    var peaks = 0, closures = 0
    for i in 1..<jaw.count-1 {
        if jaw[i] > 0.3, jaw[i] >= jaw[i-1], jaw[i] > jaw[i+1] { peaks += 1 }
        if jaw[i] == 0, jaw[i-1] > 0 { closures += 1 }
    }
    #expect(peaks == 6)
    // Five closures between the morae and the return to rest in the tail silence.
    #expect(closures == 6 && jaw[0] == 0)

    p.input = try KanaTiming.line(kana: "あいうえお", timing: .mora(0.3))
    let vowels = try Performer(p)
    let a = vowels.pose(at: 0.15), i = vowels.pose(at: 0.45), u = vowels.pose(at: 0.75)
    let e = vowels.pose(at: 1.05), o = vowels.pose(at: 1.35)
    #expect(a[.jawOpen] > max(i[.jawOpen], u[.jawOpen], e[.jawOpen], o[.jawOpen]))
    #expect(i[.mouthStretchLeft] > max(a[.mouthStretchLeft], u[.mouthStretchLeft], o[.mouthStretchLeft]))
    #expect(u[.mouthPucker] > max(a[.mouthPucker], i[.mouthPucker], e[.mouthPucker]))
    #expect(e[.mouthStretchLeft] > i[.mouthStretchLeft] && e[.jawOpen] > i[.jawOpen])
    #expect(o[.mouthFunnel] > max(a[.mouthFunnel], i[.mouthFunnel], u[.mouthFunnel], e[.mouthFunnel]))
}

@Test func japaneseSentencesAlignWithKanaPauses() throws {
    var p = Project()
    p.language = "ja"
    // The comma pause stays inside the first spoken group. Only 。 separates groups.
    p.input = try KanaTiming.line(kana: "きょうわ、ほんとうにうれしい。でもすこしつかれた。", timing: .mora(0.14), lead: 0.1, tail: 0.2)
    p.emotionText = EmotionText("今日は、本当に嬉しい。\nでも少し疲れた。")
    let driver = try Performer(p)
    let arc = try #require(driver.emotionArc)
    print("Japanese aligned arc sources \(arc.map(\.source.rawValue))")
    #expect(arc.count == 2)
    #expect(arc.allSatisfy { $0.source != .missingAlignment && $0.source != .missingText })
    // 12 morae and a two-mora comma, a four-mora pause, then 9 morae.
    #expect(abs(arc[0].start - 0.1) < 1e-9 && abs(arc[0].end - (0.1 + 14 * 0.14)) < 1e-6)
    #expect(abs(arc[1].start - (0.1 + 18 * 0.14)) < 1e-6 && abs(arc[1].end - (0.1 + 27 * 0.14)) < 1e-6)
    #expect(abs(driver.speech.duration - (0.3 + 27 * 0.14)) < 1e-6)
    p.emotionText = EmotionText("一文だけ。")
    #expect(try Performer(p).emotionArc?.first?.source == .missingAlignment)
}

@Test func japaneseWordListsMatchWholeTokens() throws {
    let words = EmotionLexicon.japanese
    func hits(_ sentence: String) -> (up: Bool, down: Bool) {
        EmotionLexicon.hits(in: sentence, language: "ja", intensifiers: Set(words.intensifiers), softeners: Set(words.softeners))
    }
    #expect(hits("とても嬉しいです。") == (true, false))
    #expect(hits("本当にありがとう。") == (true, false))
    #expect(hits("あまり嬉しくない。") == (false, true))
    #expect(hits("今日は晴れです。") == (false, false))
    // 少年 contains the first character of 少し but is another word.
    #expect(hits("少年が走る。") == (false, false))
    #expect(EmotionLexicon.standard(for: "ja") == words && EmotionLexicon.standard(for: nil) == EmotionLexicon())
    let english = EmotionLexicon()
    let plain = EmotionLexicon.hits(in: "I am not really sure, notable.", language: "en",
                                    intensifiers: Set(english.intensifiers), softeners: Set(english.softeners))
    #expect(plain == (true, true))
    #expect(EmotionLexicon.hits(in: "A notable day", language: nil, intensifiers: [], softeners: ["not"]) == (false, false))
    try words.validate()
}

@Test func kanaCommandWritesALineThatBakes() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kana-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let reading = root.appendingPathComponent("Examples/Kana.txt").path
    let line = folder.appendingPathComponent("line.speech-info.json").path
    let message = try Engine.run(["kana", reading, "--mora", "0.15", "--lead", "0.1", "--tail", "0.2", "--out", line])
    #expect(message == "Wrote 18 morae and 2 pauses over 3.900 s to line.speech-info.json.")
    let track = folder.appendingPathComponent("line.facetrack").path
    #expect(try Engine.run(["bake", line, "--emotion", "happy", "--out", track]) == "Wrote 235 frames to line.facetrack.")
    #expect(try Engine.run(["inspect", track]).hasPrefix("FTRK v1 · 235 frames"))
    let trackBytes = try Data(contentsOf: URL(fileURLWithPath: track))
    #expect(throws: StudioError.self) { try Engine.run(["kana", reading, "--mora", "0.15", "--out", track]) }
    #expect(try Data(contentsOf: URL(fileURLWithPath: track)) == trackBytes)
    let again = folder.appendingPathComponent("again.json").path
    _ = try Engine.run(["kana", reading, "--duration", "3.9", "--lead", "0.1", "--tail", "0.2", "--out", again])
    #expect(try Data(contentsOf: URL(fileURLWithPath: again)) == Data(contentsOf: URL(fileURLWithPath: line)))
    #expect(throws: StudioError.self) { try Engine.run(["kana", reading, "--out", line]) }
    #expect(throws: StudioError.self) { try Engine.run(["kana", reading, "--mora", "0.15", "--duration", "2", "--out", line]) }
}

@Test func syntheticEnglishContactsCloseAtRandomDurations() throws {
    // Seeded ARPAbet-style timings with contacts as short as one 60 Hz frame.
    let inventory: [(String, String)] = [
        ("P","PP"), ("B","PP"), ("M","PP"), ("F","FF"), ("V","FF"), ("AA","aa"), ("IY","ih"), ("OW","oh"),
        ("UW","ou"), ("EH","E"), ("T","DD"), ("K","kk"), ("S","SS"), ("R","RR"), ("TH","TH"), ("CH","CH"), ("sil","sil")
    ]
    var state: UInt64 = 0x5EED
    func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    var phones = [Phoneme](), mouth = [Segment](), t = 0
    for _ in 0..<400 {
        let (phone, viseme) = inventory[Int(next() * Double(inventory.count))]
        let length = 16_667 + Int(next() * 180_000)
        let a = Double(t)/1e6, b = Double(t + length)/1e6
        phones.append(Phoneme(phoneme: phone, start: a, end: b, stress: next() < 0.2 ? "primary" : "unstressed", source: phone))
        mouth.append(Segment(viseme: viseme, start: a, end: b, weight: 0.5 + 0.5 * next()))
        t += length
    }
    var p = Project()
    p.input = try JSONEncoder().encode(Speech(duration: Double(t)/1e6, visemes: mouth, phonemeTrack: phones))
    p["jaw"] = 2
    p["lip"] = 2
    p["intensity"] = 1
    var bilabial = 0, labiodental = 0, missed = 0
    for emotion in Engine.emotions.indices {
        p["emotion"] = Double(emotion)
        let driver = try Performer(p)
        var hit = [Bool](repeating: false, count: phones.count)
        var index = 0
        for frame in 0..<driver.count {
            let time = min(Double(frame)/60, driver.speech.duration)
            while index < phones.count - 1, phones[index].end <= time { index += 1 }
            let phone = phones[index]
            guard phone.start <= time, time < phone.end else { continue }
            let pose = driver.pose(at: time)
            if ["P","B","M"].contains(phone.phoneme) {
                hit[index] = true
                bilabial += 1
                #expect(pose[.mouthClose] == 1 && pose[.jawOpen] == 0 && pose[.tongueOut] == 0 && pose[.mouthPressLeft] == 0.85)
            } else if ["F","V"].contains(phone.phoneme) {
                hit[index] = true
                labiodental += 1
                #expect(pose[.mouthClose] == 1 && pose[.jawOpen] == 0 && pose[.mouthRollLower] == 1 && pose[.mouthShrugLower] == 0.8)
            }
        }
        for (i, phone) in phones.enumerated() where ["P","B","M","F","V"].contains(phone.phoneme) && !hit[i] { missed += 1 }
    }
    let contacts = phones.filter { ["P","B","M","F","V"].contains($0.phoneme) }.count
    print("English synthetic contacts \(contacts) per expression, \(bilabial) bilabial and \(labiodental) labiodental frames, \(missed) unsampled")
    #expect(contacts > 80 && missed == 0)
}
