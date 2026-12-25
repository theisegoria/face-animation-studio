import Foundation
import Network
import Testing
import simd
import CompanionFormat
import CompanionFixtures
import CompanionLink
@testable import StudioKit

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var pose = LivePose()
    private var order = [Int]()
    private var done: CheckedContinuation<Void, Never>?
    private var target = 0

    func handle(_ event: Data) -> Data? {
        lock.lock(); defer { lock.unlock() }
        if case .frame(let sequence, _)? = try? FaceLive.decode(event) { order.append(sequence) }
        let answer = try? pose.handle(event)
        if pose.received >= target, target > 0 { done?.resume(); done = nil }
        return answer ?? nil
    }

    func wait(for count: Int) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            target = count
            if pose.received >= count { lock.unlock(); continuation.resume() } else { done = continuation; lock.unlock() }
        }
    }

    var state: (received: Int, missed: Int, ordered: Bool, jaw: Float) {
        lock.lock(); defer { lock.unlock() }
        return (pose.received, pose.missed, order == Array(0..<order.count), pose.values[Track.names.firstIndex(of: "jawOpen") ?? 0])
    }
}

@Test func liveEventsRoundTripAndDriveThePose() throws {
    let capture = try SyntheticFaceCapture.make(seconds: 3, audio: false)
    let frame = capture.frames[100]
    #expect(try FaceLive.decode(FaceLive.encode(.frame(sequence: 7, frame))) == .frame(sequence: 7, frame))
    #expect(try FaceLive.decode(FaceLive.encode(.ping(3))) == .ping(3) && FaceLive.decode(FaceLive.encode(.pong(3))) == .pong(3))
    #expect(FaceLive.encode(.frame(sequence: 7, frame)).count < 1024)
    #expect(String(decoding: FaceLive.encode(.ping(3)), as: UTF8.self) == #"{"id":3,"name":"ping","type":"event"}"#)
    #expect(throws: CaptureError.self) { try FaceLive.decode(Data(#"{"type":"event","name":"wave"}"#.utf8)) }
    #expect(throws: CaptureError.self) { try FaceLive.decode(Data(#"{"type":"event","name":"face","seq":1,"frame":"AAAA"}"#.utf8)) }

    // Fed frame by frame, the live pose equals the imported take: the first frame is the rest pose in both.
    let track = try CaptureImport.convert(capture).track
    var pose = LivePose()
    var worst: Float = 0
    for (index, frame) in capture.frames.enumerated() {
        let values = pose.apply(sequence: index, frame)
        for slot in 0..<61 { worst = max(worst, abs(values[slot] - track.frames[index][slot])) }
    }
    #expect(worst < 1e-4, "live and imported poses differ by \(worst)")
    #expect(pose.received == 181 && pose.missed == 0)
    pose.apply(sequence: 185, capture.frames[180])
    #expect(pose.missed == 4)
    #expect(try pose.handle(FaceLive.encode(.ping(9))) == FaceLive.encode(.pong(9)))
    #expect(throws: StudioError.self) { try pose.handle(Data("{}".utf8)) }

    var latency = FaceLive.Latency()
    #expect(latency.median == nil)
    for (id, time) in [(1, 0.010), (2, 0.030), (3, 0.020)] { latency.sent(id, at: 5); latency.answered(id, at: 5 + time) }
    latency.answered(99, at: 6)
    #expect(abs((latency.median ?? 0) - 0.020) < 1e-12 && latency.samples.count == 3)
}

/// P2-1: sixty seconds of 60 Hz frames over a real TLS loopback link, with a ping every second.
@Test(.timeLimit(.minutes(3))) func sixtySecondsAtSixtyHertzArriveWithoutADrop() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("capture-live-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let identity = try LinkIdentity.loadOrCreate(folder: root.appendingPathComponent("identity"), secrets: MemorySecretStore(), commonName: "Live Test")
    var configuration = LinkHost.Configuration(instance: UUID(), studio: Studio.cli, accepts: [:], live: [FaceLive.format], inbox: root)
    configuration.advertise = false
    configuration.loopbackOnly = true
    let host = LinkHost(identity: identity.identity, leafSHA256: identity.leafSHA256, configuration: configuration) { $0.kind == .live }
    defer { host.stop() }
    let counter = Counter()
    host.onLive { session, _ in
        Task {
            do {
                for try await event in session.events { if let answer = counter.handle(event) { try await session.send(answer) } }
            } catch { Issue.record("the studio side failed: \(error)") }
        }
    }
    let port = try await host.start()
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)))
    let session = try await LinkClient.live(format: FaceLive.format, to: endpoint, code: host.newPairingCode())
    let capture = try SyntheticFaceCapture.make(seconds: 10, audio: false)
    let total = 3600
    let pongs = Task { () -> [Int: Double] in
        var arrivals = [Int: Double]()
        for try await event in session.events {
            if case .pong(let id) = try FaceLive.decode(event) {
                arrivals[id] = Date().timeIntervalSinceReferenceDate
                if arrivals.count == 60 { break }
            }
        }
        return arrivals
    }
    let clock = ContinuousClock(), start = clock.now
    var latency = FaceLive.Latency()
    for index in 0..<total {
        try await clock.sleep(until: start + .nanoseconds(Int64(index) * 1_000_000_000 / 60))
        try await session.send(FaceLive.encode(.frame(sequence: index, capture.frames[index % 600])))
        if index % 60 == 0 {
            latency.sent(index / 60, at: Date().timeIntervalSinceReferenceDate)
            try await session.send(FaceLive.encode(.ping(index / 60)))
        }
    }
    let elapsed = start.duration(to: clock.now)
    await counter.wait(for: total)
    for (id, time) in try await pongs.value { latency.answered(id, at: time) }
    session.close()
    let state = counter.state
    print("live loopback: \(state.received) frames in \(elapsed), missed \(state.missed), \(latency.samples.count) pings, median round trip \((latency.median ?? 0) * 1000) ms")
    #expect(state.received == total && state.missed == 0 && state.ordered)
    #expect(elapsed >= .seconds(59.9) && elapsed < .seconds(62))
    #expect(latency.samples.count == 60 && (latency.median ?? 1) < 0.25)
}

@Test func captureSetListsTakesWithTheirTimingAndWords() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("capture-set-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let captures = folder.appendingPathComponent("captures")
    try FileManager.default.createDirectory(at: captures.appendingPathComponent("day2"), withIntermediateDirectories: true)
    let first = try SyntheticFaceCapture.make(seconds: 2)
    try first.write(to: captures.appendingPathComponent("A.facecapture"))
    var second = try SyntheticFaceCapture.make(seconds: 3, audio: false)
    second.words = [WordTiming(word: "Hold", start: 0.4, end: 0.6, confidence: 0.9)]
    second.studio.take = 2
    second = try FaceCapture(captureId: try #require(UUID(uuidString: "11111111-2222-4333-8444-555555555555")), createdAt: Date(timeIntervalSince1970: 0), app: second.manifest.app,
                             device: second.manifest.device, clock: second.manifest.clock, studio: second.studio, frames: second.frames,
                             audio: nil, speech: nil, words: second.words)
    try second.write(to: captures.appendingPathComponent("day2/B.facecapture"))
    let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples/Closures.speech-info.json")
    try FileManager.default.copyItem(at: example, to: captures.appendingPathComponent("A.speech-info.json"))
    // A damaged bundle is listed as skipped, with the reason, and does not stop the others.
    try first.write(to: captures.appendingPathComponent("C.facecapture"))
    try Data("FCAX".utf8).write(to: captures.appendingPathComponent("C.facecapture/frames.bin"))

    let output = folder.appendingPathComponent("set.json")
    let summary = try CaptureCommand.run(["capture-set", captures.path, "--out", output.path])
    #expect(summary.hasPrefix("2 takes, 5.0 s, 1 with speech timing, 1 with words → set.json"))
    #expect(summary.contains("Skipped captures/C.facecapture: "))
    let listing = try JSONDecoder().decode(CaptureSet.Listing.self, from: Data(contentsOf: output))
    #expect(listing.format == CaptureSet.format && listing.formatVersion == 1 && listing.takes.count == 2 && listing.skipped.count == 1)
    let a = listing.takes[0], b = listing.takes[1]
    #expect(a.capture == "captures/A.facecapture" && a.audio == "captures/A.facecapture/speech24k.wav")
    #expect(a.speechInfo == "captures/A.speech-info.json" && a.words == nil && a.frames == 121 && a.trackFrames == 121)
    #expect(a.text == "Hold the door." && a.language == "en" && a.device == "synthetic" && a.neutral.end == 1.5)
    #expect(b.capture == "captures/day2/B.facecapture" && b.audio == nil && b.speechInfo == nil && b.take == 2)
    #expect(b.words == [WordTiming(word: "Hold", start: 0.4, end: 0.6, confidence: 0.9)] && b.captureId.lowercased() == "11111111-2222-4333-8444-555555555555")
    #expect(a.manifestSHA256 == CaptureBundle.sha256(try Data(contentsOf: captures.appendingPathComponent("A.facecapture/manifest.json"))))
    // The same folder gives the same bytes.
    let bytes = try Data(contentsOf: output)
    _ = try CaptureCommand.run(["capture-set", captures.path, "--out", output.path])
    #expect(try Data(contentsOf: output) == bytes)
    let unrelated = folder.appendingPathComponent("Notes.json")
    try Data("{}".utf8).write(to: unrelated)
    for original in [unrelated, captures.appendingPathComponent("A.speech-info.json"),
                     captures.appendingPathComponent("A.facecapture/manifest.json"),
                     captures.appendingPathComponent("day2/B.facecapture/words.json")] {
        let before = try Data(contentsOf: original)
        #expect(throws: StudioError.self) { try CaptureCommand.run(["capture-set", captures.path, "--out", original.path]) }
        #expect(try Data(contentsOf: original) == before)
    }
    for name in ["day2/B.json", "day2/B.speech-info.json", "A.facecapture/Unexpected.json"] {
        let destination = captures.appendingPathComponent(name)
        #expect(throws: StudioError.self) { try CaptureCommand.run(["capture-set", captures.path, "--out", destination.path]) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["capture-set", folder.appendingPathComponent("none").path, "--out", output.path]) }
    #expect(throws: StudioError.self) { try CaptureCommand.run(["capture-set", captures.path, "--out", folder.appendingPathComponent("set.txt").path]) }
}
