import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import StudioKit

/// An imported capture in the studio's own preview: the schematic face, the channel meters and the import report.
struct CaptureViewer: View {
    let document: CaptureDocument
    let source: URL?
    @State private var time = 0.0
    @State private var playing = false
    @State private var muted = false
    @State private var allChannels = false
    @State private var failure: String?
    @State private var output: URL?

    private var capture: ImportedCapture { document.capture }

    var body: some View {
        let pose = capture.pose(at: time * capture.duration)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Theme.viewportBackground
                    FaceSchematic(values: pose)
                        .accessibilityLabel("Captured face")
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.viewportPanel))
                VStack(alignment: .leading, spacing: 8) {
                    ChannelMeters(values: pose, all: $allChannels)
                    ScrollView {
                        Text(capture.report.lines.joined(separator: "\n"))
                            .font(.caption).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(width: 300)
            }.padding(Theme.Spacing.content)
            Divider()
            HStack(spacing: 12) {
                Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: [])
                Slider(value: Binding(get: { time }, set: { playing = false; time = $0 }), in: 0...1) { Text("Playback") }
                Text(String(format: String(localized: "%.2f / %.2f s"), time * capture.duration, capture.duration)).monospacedDigit()
                if capture.speech != nil { Toggle("Mute", isOn: $muted).toggleStyle(.checkbox) }
                if let output {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                }
            }.font(.callout).controlSize(.small).padding(.horizontal, 16).frame(height: 42)
        }
        .navigationSubtitle(capture.report.prompt)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Face Track…") { save("facetrack") }
                    Button("Track JSON…") { save("json") }
                    Button("Channel Table…") { save("csv") }
                }
                Button("Link to Project…", systemImage: "link") { link() }.disabled(source == nil)
            }
        }
        .sheet(isPresented: $allChannels) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("All 52 channels").font(.headline)
                    Spacer()
                    Button("Done") { allChannels = false }.keyboardShortcut(.defaultAction)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(FaceStyle.channels, id: \.self) { name in ChannelMeter(name: name, values: pose).padding(.horizontal, 6) }
                    }
                }
            }.padding(20).frame(width: 550, height: 500)
        }
        .alert("Capture", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
        .task(id: playing) { if playing { await play() } }
        .onDisappear { playing = false }
        .tint(Color.studio)
    }

    private func play() async {
        guard capture.duration > 0 else { playing = false; return }
        if time >= 1 { time = 0 }
        let start = time * capture.duration
        var player: AVAudioPlayer?
        if let speech = capture.speech, !muted, let voice = try? AVAudioPlayer(data: speech) {
            voice.currentTime = min(start, voice.duration)
            if voice.play() { player = voice }
        }
        defer { player?.stop() }
        let clock = ContinuousClock()
        let began = clock.now
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            let elapsed = began.duration(to: clock.now).components
            let wall = start + Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            let seconds = player.flatMap { $0.isPlaying ? $0.currentTime : nil } ?? wall
            if seconds >= capture.duration {
                time = 1
                playing = false
                break
            }
            time = seconds / capture.duration
        }
    }

    private func save(_ format: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .data]
        panel.nameFieldStringValue = (source?.deletingPathExtension().lastPathComponent ?? "Capture") + "." + format
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try capture.write(to: url)
            output = url
        } catch { failure = error.localizedDescription }
    }

    /// Copies the bundle beside a project and records it in that project's references.
    private func link() {
        guard let source else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = StudioDocument.readableContentTypes
        panel.message = String(localized: "Choose the project that should reference this capture. The project needs history enabled.")
        guard panel.runModal() == .OK, let project = panel.url else { return }
        do {
            let reference = try CaptureLink.attach(bundle: source, toProject: project)
            output = project.deletingLastPathComponent().appendingPathComponent(reference.path)
        } catch { failure = error.localizedDescription }
    }
}
