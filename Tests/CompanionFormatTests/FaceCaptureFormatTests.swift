import Foundation
import Testing
import CompanionFixtures
@testable import CompanionFormat

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("facecapture-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func contents(_ bundle: URL) throws -> [String: Data] {
    var files = [String: Data]()
    for name in try FileManager.default.contentsOfDirectory(atPath: bundle.path) {
        files[name] = try Data(contentsOf: bundle.appendingPathComponent(name))
    }
    return files
}

/// Writes the fixture, lets `edit` damage it, fixes the manifest hashes unless told not to, and reads it back.
private func rejection(rehash: Bool = true, _ edit: (inout [String: Data], inout CaptureManifest) throws -> Void) throws -> String {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("Damaged.facecapture")
    try SyntheticFaceCapture.make(seconds: 2).write(to: bundle)
    var files = try contents(bundle)
    var manifest = try JSONDecoder().decode(CaptureManifest.self, from: files["manifest.json"] ?? Data())
    try edit(&files, &manifest)
    if rehash {
        for index in manifest.files.indices {
            let data = files[manifest.files[index].path] ?? Data()
            manifest.files[index].bytes = data.count
            manifest.files[index].sha256 = CaptureBundle.sha256(data)
        }
    }
    if files["manifest.json"] != nil, !manifest.unknown.keys.contains("raw") {
        files["manifest.json"] = try CaptureJSON.encode(manifest)
    }
    for (name, data) in files { try data.write(to: bundle.appendingPathComponent(name)) }
    do {
        _ = try FaceCapture.read(bundle)
        return "accepted"
    } catch { return error.localizedDescription }
}

private func setFloat(_ value: Float, frame: Int, slot: Int, in data: inout Data) {
    let offset = FaceFrameFile.headerBytes + frame * FaceFrame.recordBytes + 12 + slot * 4
    withUnsafeBytes(of: value.bitPattern.littleEndian) { data.replaceSubrange(offset..<offset+4, with: $0) }
}

@Test func fixtureHasTheDocumentedShape() throws {
    let capture = try SyntheticFaceCapture.make()
    #expect(capture.frames.count == 601)
    #expect(capture.studio.durationSeconds == 10)
    #expect(capture.studio.blendShapeNames.count == 52)
    #expect(FaceFrame.recordBytes == 424)
    let files = try capture.files()
    #expect(files.map(\.name) == ["manifest.json", "frames.bin", "audio.wav", "speech24k.wav"])
    let total = files.reduce(0) { $0 + $1.data.count }
    #expect(total < 2 << 20, "the fixture must stay under 2 MiB, it is \(total) bytes")
    let jaw = try #require(FaceFrame.blendShapeNames.firstIndex(of: "jawOpen"))
    // 1/16 s into the motion a 4 Hz sine is at its peak.
    let peak = 90 + 60 / 16
    #expect(abs(Double(capture.frames[peak].values[jaw]) - SyntheticFaceCapture.jawOpen(at: Double(peak) / 60)) < 1e-6)
    #expect(capture.frames[peak].values[jaw] > 0.9)
    #expect(capture.frames[45].values.prefix(52).allSatisfy { $0 == 0 })
    let wave = try WAV.decode(try #require(capture.audio))
    #expect(wave.sampleRate == 48_000 && wave.samples.count == 480_000)
    for frame in SyntheticFaceCapture.clickFrames(seconds: 10) {
        #expect(wave.samples[frame * 800] == 29_491)
    }
    let speech = try WAV.decode(try #require(capture.speech))
    #expect(speech.sampleRate == 24_000 && speech.samples.count == 240_000)
}

@Test func fixtureIsDeterministic() throws {
    let a = try SyntheticFaceCapture.make().files(), b = try SyntheticFaceCapture.make().files()
    #expect(a.map(\.data) == b.map(\.data))
}

@Test func roundTripIsByteIdentical() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = folder.appendingPathComponent("A.facecapture"), second = folder.appendingPathComponent("B.facecapture")
    let capture = try SyntheticFaceCapture.make()
    try capture.write(to: first)
    let read = try FaceCapture.read(first)
    #expect(read == capture)
    try read.write(to: second)
    let a = try contents(first), b = try contents(second)
    #expect(a.keys.sorted() == ["audio.wav", "frames.bin", "manifest.json", "speech24k.wav"])
    #expect(a == b)
}

@Test func wordsAndUnknownFieldsSurviveARoundTrip() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    var capture = try SyntheticFaceCapture.make(seconds: 2)
    capture.words = [WordTiming(word: "Hold", start: 0.42, end: 0.61, confidence: 0.93)]
    capture.manifest.unknown["futureField"] = .object(["kept": .bool(true), "count": .integer(3)])
    if case .object(var studio) = capture.manifest.studio {
        studio["futureStudioField"] = .string("kept")
        capture.manifest.studio = .object(studio)
    }
    let first = folder.appendingPathComponent("A.facecapture"), second = folder.appendingPathComponent("B.facecapture")
    try capture.write(to: first)
    let read = try FaceCapture.read(first)
    #expect(read.words == capture.words)
    #expect(read.manifest.unknown["futureField"] == .object(["kept": .bool(true), "count": .integer(3)]))
    #expect(read.manifest.studio["futureStudioField"] == .string("kept"))
    try read.write(to: second)
    #expect(try contents(first) == contents(second))
}

@Test func rejectsWrongMagic() throws {
    let message = try rejection { files, _ in files["frames.bin"]?.replaceSubrange(0..<4, with: Data("FCAX".utf8)) }
    #expect(message == "frames.bin does not start with the FCAP magic.")
}

@Test func rejectsFrameCountMismatch() throws {
    let header = try rejection { files, _ in
        withUnsafeBytes(of: UInt32(100).littleEndian) { files["frames.bin"]?.replaceSubrange(8..<12, with: $0) }
    }
    #expect(header == "Frame count mismatch: the frames.bin header says 100 frames, but the file holds 121 (51320 bytes).")
    let manifest = try rejection { _, manifest in
        var studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        studio.frameCount = 120
        manifest.studio = try JSONValue.wrap(studio)
    }
    #expect(manifest == "Frame count mismatch: the manifest says 120 frames, but frames.bin holds 121.")
}

@Test func rejectsNonFiniteValues() throws {
    let message = try rejection { files, _ in
        var data = files["frames.bin"] ?? Data()
        setFloat(.nan, frame: 7, slot: 60, in: &data)
        files["frames.bin"] = data
    }
    #expect(message == "Frame 7 has a non-finite value in float 60.")
    let infinite = try rejection { files, _ in
        var data = files["frames.bin"] ?? Data()
        setFloat(.infinity, frame: 3, slot: 2, in: &data)
        files["frames.bin"] = data
    }
    #expect(infinite == "Frame 3 has a non-finite value in float 2.")
}

@Test func rejectsTimestampsThatDoNotIncrease() throws {
    let message = try rejection { files, _ in
        var data = files["frames.bin"] ?? Data()
        let a = FaceFrameFile.headerBytes + 4 * FaceFrame.recordBytes, b = a + FaceFrame.recordBytes
        data.replaceSubrange(b..<b+8, with: data.subdata(in: a..<a+8))
        files["frames.bin"] = data
    }
    #expect(message.hasPrefix("Timestamps are not strictly increasing at frame 5 "))
}

@Test func rejectsHashMismatch() throws {
    let message = try rejection(rehash: false) { files, _ in
        var data = files["audio.wav"] ?? Data()
        data[data.count - 1] ^= 1
        files["audio.wav"] = data
    }
    #expect(message == "SHA-256 mismatch for audio.wav: the file does not match the manifest.")
    let size = try rejection(rehash: false) { files, _ in files["frames.bin"]?.append(0) }
    #expect(size == "frames.bin is 51321 bytes, but the manifest says 51320.")
    let missing = try rejection(rehash: false) { _, manifest in
        manifest.files.append(.init(path: "extra.bin", role: "frames", bytes: 1, sha256: String(repeating: "0", count: 64)))
    }
    #expect(missing == "The capture is missing extra.bin.")
}

@Test func rejectsCoefficientsOutsideRange() throws {
    func attempt(_ value: Float) throws -> String {
        try rejection { files, _ in
            var data = files["frames.bin"] ?? Data()
            setFloat(value, frame: 2, slot: 24, in: &data)
            files["frames.bin"] = data
        }
    }
    #expect(try attempt(1.0005) == "accepted")
    #expect(try attempt(-0.0005) == "accepted")
    #expect(try attempt(1.002) == "Frame 2 coefficient jawOpen is 1.002, outside 0 to 1.")
    #expect(try attempt(-0.002) == "Frame 2 coefficient jawOpen is -0.002, outside 0 to 1.")
}

@Test func rejectsANewerFormatVersion() throws {
    let message = try rejection { _, manifest in manifest.formatVersion = 2 }
    #expect(message == "The capture uses formatVersion 2, but this importer reads up to formatVersion 1. Update the studio.")
    let other = try rejection { _, manifest in manifest.format = "io.github.theisegoria.motioncapture" }
    #expect(other == "The capture format is io.github.theisegoria.motioncapture, not io.github.theisegoria.facecapture.")
}

@Test func rejectsUnsafePathsAndBadFields() throws {
    let path = try rejection(rehash: false) { _, manifest in manifest.files[0].path = "../frames.bin" }
    #expect(path == "The capture manifest names an unsafe or repeated file path: ../frames.bin")
    let emotion = try rejection { _, manifest in
        var studio = try manifest.studio.unwrap(FaceCaptureStudio.self)
        studio.prompt.emotion = "bored"
        manifest.studio = try JSONValue.wrap(studio)
    }
    #expect(emotion == "The prompt emotion bored is not one of the studio's 12 names.")
    let large = try rejection(rehash: false) { _, manifest in manifest.files[1].bytes = 2 << 30 }
    #expect(large.hasSuffix("above the 1 GiB limit."))
    let overflow = try rejection(rehash: false) { _, manifest in manifest.files[0].bytes = Int.max }
    #expect(overflow.hasSuffix("above the 1 GiB limit."))
    #expect(!CaptureBundle.isSafe(path: "Manifest.JSON"))
    #expect(!CaptureBundle.isSafe(path: "manifest.json") && !CaptureBundle.isSafe(path: ".hidden") && CaptureBundle.isSafe(path: "frames.bin"))
}

@Test func captureReadsRejectLinksEvenWhenTheBytesMatch() throws {
    let folder = try scratch()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: folder) }
    let bundle = folder.appendingPathComponent("Linked.facecapture")
    try SyntheticFaceCapture.make(seconds: 1).write(to: bundle)
    for name in [FaceCapture.framesFile, CaptureBundle.manifestName] {
        let local = bundle.appendingPathComponent(name)
        let outside = folder.appendingPathComponent(name)
        try fm.moveItem(at: local, to: outside)
        try fm.createSymbolicLink(at: local, withDestinationURL: outside)
        #expect(throws: CaptureError.self) { try FaceCapture.read(bundle) }
        try fm.removeItem(at: local)
        try fm.moveItem(at: outside, to: local)
    }
}

@Test func streamingWriterMatchesTheEncoder() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let frames = try SyntheticFaceCapture.make(seconds: 1, audio: false).frames
    let url = folder.appendingPathComponent("frames.bin")
    let writer = try FaceFrameWriter(url: url)
    try writer.append(Array(frames[..<20]))
    try writer.append(Array(frames[20...]))
    try writer.finish()
    #expect(try Data(contentsOf: url) == FaceFrameFile.encode(frames))
    #expect(try FaceFrameFile.decode(Data(contentsOf: url)) == frames)
}

@Test func speechCopyClipsPrerollAndPadsOnTheFrameClock() throws {
    let start = 1_000.0
    func speech(_ input: [Int16], rate: Int = 24_000, delay: Double, duration: Double) throws -> [Int16] {
        let data = input.withUnsafeBufferPointer {
            FaceCapture.speechCopy(of: $0, sampleRate: rate, firstSampleTime: start + delay,
                                   from: start, to: start + duration)
        }
        let wave = try WAV.decode(data)
        #expect(wave.sampleRate == 24_000)
        return wave.samples
    }
    let tick = 1.0 / 24_000
    let source: [Int16] = [11, 12, 13, 14]
    #expect(try speech(source, delay: -2 * tick, duration: 4 * tick) == [13, 14, 0, 0])
    #expect(try speech(source, delay: 2 * tick, duration: 4 * tick) == [0, 0, 11, 12])
    #expect(try speech(source, delay: -1, duration: 3 * tick) == [0, 0, 0])
    #expect(try speech(source, delay: 1, duration: 3 * tick) == [0, 0, 0])
    #expect(try speech(source, delay: 0, duration: 0).isEmpty)
    // An implausible frame clock must not trigger a huge allocation or an Int conversion trap.
    #expect(try speech(source, delay: 0, duration: .greatestFiniteMagnitude) == source)
    #expect(try speech(source, rate: .max, delay: 0, duration: 1).isEmpty)
    #expect(try speech(source, rate: 4_000_000, delay: 0, duration: 1).isEmpty)
    #expect(WAV.resample(source, from: 1, to: Double.greatestFiniteMagnitude).isEmpty)

    // The mic covers 100 ms inside a 251 ms take. Round its position on the
    // destination clock once, independently of the 44.1 kHz input sample grid.
    let converted = try speech([Int16](repeating: 9_000, count: 4_410), rate: 44_100, delay: 0.10037, duration: 0.251)
    try #require(converted.count == 6_024)
    #expect(converted.prefix(2_409).allSatisfy { $0 == 0 })
    #expect(converted[2_409..<4_809].allSatisfy { $0 > 8_990 })
    #expect(converted[4_809...].allSatisfy { $0 == 0 })
}

@Test func waveRoundTripAndResampling() throws {
    let tone = (0..<48_000).map { Int16((0.5 * sin(2 * Double.pi * 440 * Double($0) / 48_000) * 32767).rounded()) }
    let decoded = try WAV.decode(WAV.encode(tone, sampleRate: 48_000))
    #expect(decoded.sampleRate == 48_000 && decoded.samples == tone)
    let half = WAV.resample(tone, from: 48_000, to: 24_000)
    #expect(half.count == 24_000)
    // Away from the edges the 24 kHz copy is the same 440 Hz tone.
    var worst = 0.0
    for i in 200..<23_800 {
        worst = max(worst, abs(Double(half[i]) - 0.5 * sin(2 * Double.pi * 440 * Double(i) / 24_000) * 32767))
    }
    #expect(worst < 40, "largest resampling error was \(worst) of 32767")
    let other = WAV.resample(Array(tone[..<44_100]), from: 44_100, to: 24_000)
    #expect(other.count == 24_000)
    #expect(throws: CaptureError.self) { try WAV.decode(Data("not audio".utf8)) }
}
