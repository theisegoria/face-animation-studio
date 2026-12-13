import Foundation
import Testing
import CompanionFormat
import CompanionFixtures
@testable import FaceCaptureCore

/// Replays the fixture through the engine and ends the take with the given recogniser answer.
private func take(_ outcome: RecognitionOutcome, audio: Bool = true) throws -> (FaceCapture, [String], Int) {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let capture = try SyntheticFaceCapture.make(seconds: 3, audio: audio)
    let source = ManualSource()
    let engine = CaptureEngine(source: source)
    try engine.start()
    try engine.beginTake(configuration(folder, source))
    let wave = try capture.audio.map { try WAV.decode($0).samples } ?? []
    for (index, frame) in capture.frames.enumerated() {
        if !wave.isEmpty, index * 800 < wave.count {
            source.send(.audio(AudioChunk(time: frame.timestamp, sampleRate: 48_000,
                                          samples: Array(wave[(index*800)..<min(wave.count, index*800+800)]), path: "manual")))
        }
        source.send(.frame(frame))
    }
    var calls = 0
    let result = try engine.endTake { speech in
        calls += 1
        // The recogniser is handed the 24 kHz copy, already cut to the frame span.
        #expect(speech.lastPathComponent == "speech24k.wav")
        #expect(abs(WordTimings.duration(ofSpeech: speech) - 3) < 0.001)
        return WordTimings.resolve(outcome, duration: WordTimings.duration(ofSpeech: speech))
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: result.bundle.path).sorted()
    return (try FaceCapture.read(result.bundle), names, calls)
}

@Test func aToneGivesAnEmptyButValidWordsFile() throws {
    let (capture, names, calls) = try take(.noSpeech)
    #expect(calls == 1 && capture.words == [])
    #expect(names == ["audio.wav", "frames.bin", "manifest.json", "speech24k.wav", "words.json"])
    #expect(capture.manifest.files.last?.path == "words.json" && capture.manifest.files.last?.role == "words")
}

@Test func aRefusalLeavesTheTakeValidWithoutTheFile() throws {
    let (capture, names, calls) = try take(.refused("Speech recognition is not allowed for this app."))
    #expect(calls == 1 && capture.words == nil && capture.frames.count == 181)
    #expect(names == ["audio.wav", "frames.bin", "manifest.json", "speech24k.wav"])
}

@Test func aTakeWithoutAudioNeverAsksTheRecogniser() throws {
    let (capture, names, calls) = try take(.noSpeech, audio: false)
    #expect(calls == 0 && capture.words == nil && names == ["frames.bin", "manifest.json"])
}

@Test func recognisedWordsAreOrderedAndKeptInsideTheTake() throws {
    let raw = [WordTiming(word: " door ", start: 1.9, end: 3.4, confidence: 1.2),
               WordTiming(word: "Hold", start: 0.42, end: 0.61, confidence: 0.93),
               WordTiming(word: "  ", start: 0.7, end: 0.8, confidence: 0.5),
               WordTiming(word: "the", start: -0.1, end: 0.2, confidence: .nan),
               WordTiming(word: "x", start: .infinity, end: 1, confidence: 0.5)]
    let (capture, _, _) = try take(.words(raw))
    #expect(capture.words == [WordTiming(word: "the", start: 0, end: 0.2, confidence: 0),
                              WordTiming(word: "Hold", start: 0.42, end: 0.61, confidence: 0.93),
                              WordTiming(word: "door", start: 1.9, end: 3, confidence: 1)])
    #expect(WordTimings.resolve(.refused("no"), duration: 1) == nil)
}

@Test func microphoneFormatsBecomeMonoSixteenBit() {
    let floats: [Float] = [0, 0.5, -1, 1.5, .nan, 0.25, 0.75, -0.25]
    let planar = floats.withUnsafeBytes { PCM.monoInt16($0, frames: 8, channels: 1, bitsPerChannel: 32, isFloat: true, isInterleaved: false) }
    #expect(planar == [0, 16384, -32767, 32767, 0, 8192, 24575, -8192])
    let stereo = floats.withUnsafeBytes { PCM.monoInt16($0, frames: 4, channels: 2, bitsPerChannel: 32, isFloat: true, isInterleaved: true) }
    #expect(stereo == [8192, 8192, 0, 8192])
    let shorts: [Int16] = [0, 100, -32768, 32767]
    #expect(shorts.withUnsafeBytes { PCM.monoInt16($0, frames: 4, channels: 1, bitsPerChannel: 16, isFloat: false, isInterleaved: true) } == [0, 100, -32767, 32766])
    let longs: [Int32] = [0, 1 << 30, Int32.min]
    #expect(longs.withUnsafeBytes { PCM.monoInt16($0, frames: 3, channels: 1, bitsPerChannel: 32, isFloat: false, isInterleaved: true) } == [0, 16384, -32767])
    #expect(shorts.withUnsafeBytes { PCM.monoInt16($0, frames: 8, channels: 1, bitsPerChannel: 16, isFloat: false, isInterleaved: true) }.isEmpty)
    #expect(shorts.withUnsafeBytes { PCM.monoInt16($0, frames: 4, channels: 1, bitsPerChannel: 24, isFloat: false, isInterleaved: true) }.isEmpty)
}
