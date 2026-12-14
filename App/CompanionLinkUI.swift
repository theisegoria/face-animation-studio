import SwiftUI
import CoreImage.CIFilterBuiltins
import StudioKit
import CompanionFormat
import CompanionLink

/// The Mac side of the local link: one listener for the app, a pairing code, one approval at a time and the live face.
@MainActor @Observable final class CompanionLinkModel {
    static let shared = CompanionLinkModel()
    static let handoffActivity = Studio.identifier + ".capture.continue-on-mac"

    struct Pending: Identifiable {
        let id = UUID()
        let offer: LinkOffer
        let answer: CheckedContinuation<Bool, Never>
    }

    private(set) var code: PairingCode?
    private(set) var image: NSImage?
    private(set) var status = String(localized: "Not listening")
    private(set) var failure: String?
    private(set) var pending = [Pending]()
    private(set) var liveValues: [Float]?
    private(set) var liveFrames = 0
    private(set) var received = [URL]()
    /// Set when Handoff from the phone asked for a take.
    var handoffNote: String?
    private var host: LinkHost?
    private var starting = false
    private var pose = LivePose()

    private static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(Studio.name, isDirectory: true)
    }
    static var inbox: URL { support.appendingPathComponent("Captures", isDirectory: true) }

    private static var instance: UUID {
        let key = "companionLinkInstance"
        if let text = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private static let secrets = KeychainSecretStore(service: Studio.identifier + ".companion-link")

    /// Starts listening if needed and shows a fresh code.
    func begin() {
        if let host {
            show(host.newPairingCode())
            return
        }
        guard !starting else { return }
        starting = true
        failure = nil
        status = String(localized: "Preparing the secure link…")
        let secrets = Self.secrets
        let instance = Self.instance, inbox = Self.inbox, folder = Self.support.appendingPathComponent("LinkIdentity", isDirectory: true)
        Task {
            do {
                try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                let identity = try await Task.detached {
                    try LinkIdentity.loadOrCreate(folder: folder, secrets: secrets, commonName: Studio.name + " Companion Link")
                }.value
                let configuration = LinkHost.Configuration(instance: instance, studio: Studio.cli, name: Host.current().localizedName,
                                                           accepts: [CaptureImport.typeIdentifier: CaptureImport.fileExtension],
                                                           live: [FaceLive.format], inbox: inbox)
                let host = LinkHost(identity: identity.identity, leafSHA256: identity.leafSHA256, configuration: configuration) { offer in
                    await CompanionLinkModel.shared.ask(offer)
                }
                host.onBundle { url, _ in Task { @MainActor in CompanionLinkModel.shared.arrived(url) } }
                host.onLive { session, _ in Task { await CompanionLinkModel.shared.follow(session) } }
                try await host.start()
                self.host = host
                status = String(localized: "Listening on the local network")
                show(host.newPairingCode())
            } catch { failure = error.localizedDescription; status = String(localized: "Not listening") }
            starting = false
        }
    }

    func stop() {
        host?.stop()
        host = nil
        code = nil
        image = nil
        liveValues = nil
        status = String(localized: "Not listening")
        for item in pending { item.answer.resume(returning: false) }
        pending = []
    }

    /// Forgets the Mac's certificate. Every phone has to pair again.
    func resetIdentity() {
        stop()
        do {
            try LinkIdentity.reset(folder: Self.support.appendingPathComponent("LinkIdentity", isDirectory: true), secrets: Self.secrets)
        } catch { failure = error.localizedDescription }
    }

    private func show(_ next: PairingCode) {
        code = next
        image = nil
        guard let text = try? next.encoded() else { return }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = text
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return }
        let representation = NSCIImageRep(ciImage: output)
        let picture = NSImage(size: representation.size)
        picture.addRepresentation(representation)
        image = picture
    }

    private func ask(_ offer: LinkOffer) async -> Bool {
        await withCheckedContinuation { continuation in
            let item = Pending(offer: offer, answer: continuation)
            pending.append(item)
            // The link gives up after two minutes. The sheet goes with it.
            Task {
                try? await Task.sleep(for: .seconds(CompanionLink.approvalSeconds))
                self.answer(item.id, false)
            }
        }
    }

    func answer(_ id: UUID, _ approved: Bool) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).answer.resume(returning: approved)
        // A code is used once, so the next transfer needs a new one.
        if let host { show(host.newPairingCode()) }
    }

    private func arrived(_ url: URL) {
        received.insert(url, at: 0)
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSAlert(error: error).runModal() }
        }
    }

    private func follow(_ session: LinkSession) async {
        pose = LivePose()
        liveFrames = 0
        do {
            for try await event in session.events {
                if let reply = try pose.handle(event) { try await session.send(reply) }
                liveValues = pose.values
                liveFrames = pose.received
            }
        } catch { failure = error.localizedDescription }
        session.close()
        liveValues = nil
    }

    func recenter() { pose.recenter() }
}

struct PairingView: View {
    @State private var model = CompanionLinkModel.shared
    @State private var allChannels = false

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                if let image = model.image {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 220, height: 220)
                        .accessibilityLabel("Pairing code")
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.quaternary).frame(width: 220, height: 220)
                        .overlay { if model.failure == nil { ProgressView() } }
                }
                if let code = model.code, let expires = code.expiration {
                    Text("Valid until \(expires.formatted(date: .omitted, time: .standard)), for one transfer.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("New Code") { model.begin() }
                    Button("Stop Listening") { model.stop() }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Pair Face Capture").font(.headline)
                Text("On the iPhone open Face Capture, choose Macs, then Scan Pairing Code. The phone accepts only this Mac's certificate, and every take needs your approval here.")
                    .fixedSize(horizontal: false, vertical: true)
                Label(model.status, systemImage: "antenna.radiowaves.left.and.right").font(.callout)
                if let note = model.handoffNote { Label(note, systemImage: "hand.point.up.left").font(.callout) }
                if let failure = model.failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
                if let values = model.liveValues {
                    Divider()
                    HStack(alignment: .top) {
                        ZStack {
                            Theme.viewportBackground
                            FaceSchematic(values: values).accessibilityLabel("Live face")
                        }.frame(width: 180, height: 180).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.viewportPanel))
                        VStack(alignment: .leading) {
                            Text("Live preview").font(.subheadline.weight(.medium))
                            Text("\(model.liveFrames) frames").monospacedDigit().font(.caption)
                            Button("Recentre Head") { model.recenter() }.controlSize(.small)
                        }
                    }
                } else if !model.received.isEmpty {
                    Divider()
                    Text("Received").font(.subheadline.weight(.medium))
                    ForEach(model.received.prefix(5), id: \.self) { url in
                        Button(url.lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link).font(.caption)
                    }
                }
                Spacer(minLength: 0)
                Button("Reset Pairing…", role: .destructive) { model.resetIdentity() }
                    .help("Make a new certificate. Every iPhone has to pair again.")
                    .controlSize(.small)
            }.frame(width: 330, alignment: .leading)
        }
        .padding(20)
        .onAppear { model.begin() }
        .sheet(item: Binding(get: { model.pending.first }, set: { _ in })) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text(LocalizedStringKey(item.offer.kind == .live ? "Allow a live preview from the iPhone?" : "Accept this capture from the iPhone?")).font(.headline)
                if item.offer.kind == .bundle {
                    Text("Capture \(item.offer.captureId ?? "")").textSelection(.enabled)
                    Text("\(item.offer.files.count) files, \(ByteCountFormatter.string(fromByteCount: item.offer.totalBytes, countStyle: .file))")
                    Text("A capture is a recording of a person's face and voice. It is saved on this Mac only.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The phone sends face coefficients, head pose and gaze. Nothing is saved.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Decline", role: .cancel) { model.answer(item.id, false) }.keyboardShortcut(.cancelAction)
                    Button(LocalizedStringKey(item.offer.kind == .live ? "Allow" : "Accept")) { model.answer(item.id, true) }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 420)
        }
        .tint(Color.studio)
    }
}
