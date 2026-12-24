import SwiftUI
import AVFoundation
import CompanionLink

struct MacsView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var typing = false
    @State private var typed = ""

    var body: some View {
        let link = model.link
        NavigationStack {
            List {
                Section {
                    Button("Scan Pairing Code", systemImage: "qrcode.viewfinder") {
                        if model.prepareToScanCode() { scanning = true }
                    }
                    .disabled(model.isRecording || model.sealing)
                    .accessibilityIdentifier("scanCode")
                    if model.isRecording || model.sealing {
                        Text("Finish saving the current take before scanning a code.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Enter Code as Text", systemImage: "keyboard") { typing = true }
                        .accessibilityIdentifier("typeCode")
                } footer: {
                    Text("In Face Animation Studio on the Mac choose File > Pair iPhone, then scan the code it shows. This iPhone then accepts only that Mac's certificate. A code allows one transfer and lasts five minutes.")
                }
                if let status = link.status {
                    Section { Label(status, systemImage: "checkmark.circle").accessibilityIdentifier("linkStatus") }
                }
                if let failure = link.failure {
                    Section { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).accessibilityIdentifier("linkFailure") }
                }
                Section("Paired Macs") {
                    if link.macs.isEmpty {
                        Text("No Macs paired").foregroundStyle(.secondary).accessibilityIdentifier("noMacs")
                    }
                    ForEach(link.macs) { mac in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mac.name)
                            Text("\(mac.studio) · paired \(mac.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("Certificate \(mac.leafSHA256.prefix(16))…").font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        }
                        .swipeActions { Button("Revoke", systemImage: "xmark.shield", role: .destructive) { link.revoke(mac) } }
                    }
                }
                Section {
                    if link.live {
                        Button("Stop Live Preview", systemImage: "stop.circle") { link.stopLive() }
                        if let latency = link.latencyText { Text(latency).monospacedDigit().accessibilityIdentifier("latency") }
                    } else {
                        Button("Start Live Preview", systemImage: "dot.radiowaves.left.and.right") {
                            link.startLive()
                            model.startEngine()
                        }
                        .disabled(!link.canSend)
                    }
                } header: { Text("Live preview") } footer: {
                    Text("Sends face coefficients, head pose and gaze to the studio's preview while the Capture screen is tracking. Nothing is saved on either side. It needs a freshly scanned code.")
                }
                if !link.peers.isEmpty {
                    Section("Studios on this network") {
                        ForEach(link.peers) { peer in LabeledContent(peer.name, value: peer.studio) }
                    }
                }
            }
            .navigationTitle("Macs")
            .onAppear { if !link.macs.isEmpty { link.browse() } }
            .sheet(isPresented: $scanning) {
                CodeScanner { text in
                    scanning = false
                    link.accept(scanned: text)
                }
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    Text("Point the camera at the code on the Mac").padding(10).background(.thinMaterial, in: Capsule()).padding(.top, 20)
                }
            }
            .alert("Pairing code", isPresented: $typing) {
                TextField("Code text", text: $typed).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Pair") {
                    link.accept(scanned: typed)
                    typed = ""
                }
                Button("Cancel", role: .cancel) { typed = "" }
            } message: { Text("Paste the text of the pairing code.") }
        }
    }
}

/// The back camera, reading QR codes. It reports the first one it sees.
private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        let session = context.coordinator.session
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            let label = UILabel()
            label.text = String(localized: "This device has no camera to scan with. Enter the code as text instead.")
            label.numberOfLines = 0
            label.textAlignment = .center
            label.frame = controller.view.bounds.insetBy(dx: 24, dy: 24)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.backgroundColor = .systemBackground
            controller.view.addSubview(label)
            return controller
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = controller.view.bounds
        controller.view.layer.addSublayer(preview)
        context.coordinator.preview = preview
        context.coordinator.start()
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.preview?.frame = controller.view.bounds
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) { coordinator.stop() }

    /// The capture session is started and stopped off the main thread, as AVFoundation asks.
    final class Camera: @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "code-scanner")
        func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
        func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        let camera = Camera()
        var session: AVCaptureSession { camera.session }
        var preview: AVCaptureVideoPreviewLayer?
        private let found: (String) -> Void
        private var reported = false

        init(found: @escaping (String) -> Void) { self.found = found }

        func start() { camera.start() }
        func stop() { camera.stop() }

        // The delegate queue is the main queue.
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !reported, let text = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            reported = true
            stop()
            found(text)
        }
    }
}
