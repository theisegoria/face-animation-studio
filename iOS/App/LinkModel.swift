import Foundation
import Observation
import CompanionFormat
import CompanionLink

/// Sends live frames in the order they were captured, from any thread.
final class LiveSender: @unchecked Sendable {
    private let lock = NSLock()
    private var feed: AsyncStream<FaceFrame>.Continuation?

    /// Called for every frame on the capture thread. Does nothing while no preview is running.
    func push(_ frame: FaceFrame) {
        lock.lock(); let feed = feed; lock.unlock()
        feed?.yield(frame)
    }

    func begin() -> AsyncStream<FaceFrame> {
        // Only the newest frames matter for a preview: a stalled network drops old ones instead of queueing them.
        let (stream, continuation) = AsyncStream.makeStream(of: FaceFrame.self, bufferingPolicy: .bufferingNewest(30))
        lock.lock(); feed?.finish(); feed = continuation; lock.unlock()
        return stream
    }

    func end() {
        lock.lock(); feed?.finish(); feed = nil; lock.unlock()
    }
}

/// The phone's side of the local link: paired Macs, the code in hand, sending and the live preview.
@MainActor @Observable final class LinkModel {
    static let handoffActivity = "io.github.theisegoria.faceanimationstudio.capture.continue-on-mac"

    private(set) var macs = [TrustedMac]()
    private(set) var peers = [LinkPeer]()
    /// The code scanned last. It allows one transfer or one live preview until it expires.
    private(set) var code: PairingCode?
    private(set) var status: String?
    private(set) var failure: String?
    private(set) var sending = false
    private(set) var live = false
    private(set) var latencyText: String?
    let sender = LiveSender()

    private let trusted: TrustedMacs
    private var browser: LinkBrowser?
    private var session: LinkSession?
    private var liveTask: Task<Void, Never>?

    private let discoveryEnabled: Bool

    init(store: any LinkSecretStore = KeychainSecretStore(service: "io.github.theisegoria.faceanimationstudio.capture.link"),
         discoveryEnabled: Bool = true) {
        self.discoveryEnabled = discoveryEnabled
        trusted = TrustedMacs(store: store)
        macs = (try? trusted.all()) ?? []
    }

    /// True when a scanned code can still be used.
    var canSend: Bool { code.map { ($0.expiration ?? .distantPast) > Date() } ?? false }

    /// Looks for studios on the local network. iOS asks for local network access the first time.
    func browse() {
        guard discoveryEnabled, browser == nil else { return }
        let next = LinkBrowser()
        next.start { [weak self] found in Task { @MainActor in self?.peers = found } }
        browser = next
    }

    func stopBrowsing() {
        browser?.stop()
        browser = nil
        peers = []
    }

    /// Takes the text of a scanned QR code. Returns true when the Mac is now trusted.
    @discardableResult func accept(scanned text: String) -> Bool {
        do {
            let next = try PairingCode.decode(Data(text.utf8))
            let mac = try trusted.trust(next)
            code = next
            macs = try trusted.all()
            failure = nil
            status = "Paired with \(mac.name). The code allows one transfer in the next five minutes."
            browse()
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }

    func revoke(_ mac: TrustedMac) {
        do {
            try trusted.revoke(mac.leafSHA256)
            macs = try trusted.all()
            if code?.leafSHA256 == mac.leafSHA256 {
                code = nil
                stopLive()
            }
            status = "\(mac.name) is no longer trusted."
        } catch { failure = error.localizedDescription }
    }

    func revokeAll() {
        try? trusted.revokeAll()
        macs = []
        code = nil
        stopLive()
    }

    /// The studio the current code belongs to, if it is on the network and still trusted.
    private func target(accepting format: String) throws -> (LinkPeer, PairingCode) {
        guard let code, canSend else { throw LinkError("Show a new pairing code on the Mac and scan it: a code allows one transfer.") }
        guard (try? trusted.isTrusted(code.leafSHA256)) == true else { throw LinkError("That Mac is no longer trusted. Pair again.") }
        let able = peers.filter { $0.accepts.contains(format) }
        guard let peer = able.first(where: { $0.instance == code.instance }) ?? (code.instance == nil ? able.first : nil) else {
            throw LinkError("The Mac was not found on this network. Open Pair iPhone in the studio and stay on the same Wi-Fi.")
        }
        return (peer, code)
    }

    /// Sends one take to the paired Mac. The Mac's user approves it there.
    func send(_ bundle: URL) async {
        guard !sending else { return }
        sending = true
        failure = nil
        defer { sending = false }
        do {
            let (peer, code) = try target(accepting: FaceCapture.format)
            status = "Waiting for approval on \(peer.name)…"
            let listed = try await Task.detached { () -> (String, [LinkFile]) in
                let bytes = try CaptureBundle.manifestData(at: bundle)
                let manifest = try CaptureBundle.manifest(bytes, format: FaceCapture.format, maximumVersion: FaceCapture.formatVersion)
                let files = [LinkFile(path: CaptureBundle.manifestName, bytes: Int64(bytes.count), sha256: CaptureBundle.sha256(bytes))]
                    + manifest.files.map { LinkFile(path: $0.path, bytes: Int64($0.bytes), sha256: $0.sha256) }
                return (manifest.captureId, files)
            }.value
            self.code = nil
            try await LinkClient.send(bundle: bundle, format: FaceCapture.format, captureId: listed.0, files: listed.1, to: peer.endpoint, code: code)
            status = "Sent to \(peer.name)."
        } catch {
            failure = (error as? CaptureError)?.message ?? error.localizedDescription
            status = nil
        }
    }

    /// Streams the face to the studio's preview until stopped.
    func startLive() {
        guard !live else { return }
        failure = nil
        do {
            let (peer, code) = try target(accepting: FaceLive.format)
            self.code = nil
            live = true
            status = "Waiting for approval on \(peer.name)…"
            let frames = sender.begin()
            liveTask = Task { [weak self] in
                do {
                    let session = try await LinkClient.live(format: FaceLive.format, to: peer.endpoint, code: code)
                    self?.session = session
                    self?.status = "Live preview on \(peer.name)."
                    let answers = Task { [weak self] in
                        guard let events = self?.session?.events else { return }
                        var latency = FaceLive.Latency()
                        do {
                            for try await event in events {
                                guard case .pong(let id)? = try? FaceLive.decode(event) else { continue }
                                latency.sent(id, at: PingClock.shared.sent(id))
                                latency.answered(id, at: ProcessInfo.processInfo.systemUptime)
                                if let median = latency.median { self?.latencyText = String(format: "Round trip %.0f ms (median of %d)", median * 1000, latency.samples.count) }
                            }
                        } catch {}
                    }
                    defer { answers.cancel() }
                    var sequence = 0, lastPing = 0.0
                    for await frame in frames {
                        try await session.send(FaceLive.encode(.frame(sequence: sequence, frame)))
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - lastPing >= 1 {
                            lastPing = now
                            PingClock.shared.mark(sequence, at: now)
                            try await session.send(FaceLive.encode(.ping(sequence)))
                        }
                        sequence += 1
                    }
                } catch { self?.failure = error.localizedDescription }
                self?.stopLive()
            }
        } catch { failure = error.localizedDescription }
    }

    func stopLive() {
        sender.end()
        session?.close()
        session = nil
        liveTask?.cancel()
        liveTask = nil
        if live { status = nil }
        live = false
        latencyText = nil
    }
}

/// When each ping left, so its answer can be timed.
final class PingClock: @unchecked Sendable {
    static let shared = PingClock()
    private let lock = NSLock()
    private var times = [Int: Double]()

    func mark(_ id: Int, at time: Double) {
        lock.lock()
        if times.count > 120 { times.removeAll() }
        times[id] = time
        lock.unlock()
    }

    func sent(_ id: Int) -> Double {
        lock.lock(); defer { lock.unlock() }
        return times.removeValue(forKey: id) ?? ProcessInfo.processInfo.systemUptime
    }
}
