import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import StudioKit

/// Replay a measured take without running the speech or procedural gesture pipeline.
struct CaptureViewer: View {
    let document: CaptureDocument
    let source: URL?
    @State private var time = 0.0
    @State private var playing = false
    @State private var muted = false
    @State private var allChannels = false
    @State private var failure: String?
    @State private var output: URL?
    @State private var rig: FaceRig?
    @State private var rigName = ""
    @State private var readingRig = false
    @State private var fit = S11Fit.source
    @State private var showingRig = false
    @State private var camera = Camera()
    @State private var rendererFailure: String?
    @State private var exporting = false
    @State private var marks: ClosedRange<Int>?
    @State private var rejectHolds = false

    private var capture: ImportedCapture { document.capture }
    private var selection: ClosedRange<Int> {
        guard let marks, capture.fullRange.contains(marks.upperBound) else { return capture.fullRange }
        return marks
    }
    private var seek: Binding<Double> {
        Binding(get: { time },set: { value in playing = false; time = min(1,max(0,value)) })
    }
    private var range: Binding<ClosedRange<Int>> {
        Binding(get: { selection },set: { value in
            playing = false
            marks = value == capture.fullRange ? nil : value
            output = nil
        })
    }

    var body: some View {
        let pose = capture.pose(at: time * capture.duration)
        let report = try? capture.rangeReport(selection)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ZStack {
                    Theme.viewportBackground
                    if let rig, showingRig {
                        CaptureRigStage(capture:capture,rig:rig,fit:fit,time:$time,playing:playing,camera:$camera) { message in
                            rendererFailure = message
                            showingRig = false
                            failure = message
                        }
                        .id(ObjectIdentifier(rig))
                        .accessibilityLabel("Captured face")
                        .accessibilityValue(rigName)
                    } else {
                        FaceSchematic(values: pose)
                            .accessibilityLabel("Captured face")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.viewportPanel))
                VStack(alignment: .leading, spacing: 8) {
                    ChannelMeters(values: pose, all: $allChannels)
                    ScrollView {
                        if let report {
                            CaptureRangeControls(capture:capture,range:range,rejectHolds:$rejectHolds,
                                                 time:seek,report:report).disabled(exporting)
                        }
                        CaptureDetails(report:capture.report) { seconds in
                            playing = false
                            time = min(1,max(0,seconds / capture.duration))
                        }
                    }
                }.frame(width: 300)
            }.padding(Theme.Spacing.content)
            Divider()
            HStack(spacing: 12) {
                Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: [])
                Slider(value:seek,in:0...1) { Text("Playback") }
                    .faceFrameNavigation(capture.frameClock,progress:seek)
                Text(String(format: String(localized: "%.2f / %.2f s"), time * capture.duration, capture.duration)).monospacedDigit()
                if capture.speech != nil { Toggle("Mute", isOn: $muted).toggleStyle(.checkbox) }
                if showingRig {
                    Button("Reset Camera",systemImage:"viewfinder") { camera = Camera() }
                        .labelStyle(.iconOnly).keyboardShortcut("0",modifiers:.command)
                    Slider(value:$camera.zoom,in:0.35...3) { Text("Zoom") }.frame(width:90)
                }
                if exporting || readingRig { ProgressView().controlSize(.small) }
                if let output {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                }
            }.font(.callout).controlSize(.small).padding(.horizontal, 16).frame(height: 42)
        }
        .navigationSubtitle(capture.report.prompt)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                MorphRigMenu(rig:rig,rigName:rigName,rendererFailure:rendererFailure,
                             playing:$playing,readingRig:$readingRig,fit:$fit) { candidate,name,zoom in
                    rig = candidate
                    rigName = name
                    rendererFailure = nil
                    camera = Camera(zoom:zoom)
                    showingRig = candidate != nil
                }.disabled(exporting)
                if rig != nil {
                    Picker("Stage",selection:$showingRig) {
                        Text("Schematic").tag(false)
                        Text("3D Rig").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Face Track…") { save("facetrack") }
                    if let rig {
                        Button("Animated Rig (GLB)…") { save("glb",on:rig) }
                        Button("Animated Rig (glTF)…") { save("gltf",on:rig) }
                    }
                    Button("Mask Animation (GLB)…") { save("glb") }
                    Button("Mask Animation (glTF)…") { save("gltf") }
                    Button("Track JSON…") { save("json") }
                    Button("Channel Table…") { save("csv") }
                }.disabled(exporting || readingRig || report == nil || (rejectHolds && (report?.heldSamples ?? 0) > 0))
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
        .task(id: playing ? muted : nil) { if playing { await play() } }
        .onDisappear { playing = false }
        .tint(Color.studio)
    }

    private func play() async {
        guard capture.duration > 0 else { playing = false; return }
        let first = capture.seconds(at:selection.lowerBound)
        let last = capture.seconds(at:selection.upperBound)
        let inside = time >= first / capture.duration && time < last / capture.duration
        let start = inside ? time * capture.duration : first
        time = start / capture.duration
        var player: AVAudioPlayer?
        if let speech = capture.speech, !muted, let voice = try? AVAudioPlayer(data: speech), start < voice.duration {
            voice.currentTime = start
            if voice.play() { player = voice }
        }
        defer { player?.stop() }
        let clock = ContinuousClock()
        let began = clock.now
        let length = capture.duration
        await PlaybackDisplayLink.play(on: NSScreen.main, from: start, through: last, position: { [player] in
            let elapsed = began.duration(to: clock.now).components
            let wall = start + Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            return player.flatMap { $0.isPlaying ? $0.currentTime : nil } ?? wall
        }) { seconds in
            guard playing else { return }
            time = seconds / length
            if seconds >= last { playing = false }
        }
    }

    private func save(_ format: String, on target: FaceRig? = nil) {
        playing = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .data]
        let base = source?.deletingPathExtension().lastPathComponent ?? "Capture"
        let chosen = selection
        let strict = rejectHolds
        let suffix = chosen == capture.fullRange ? "" : "-\(chosen.lowerBound)-\(chosen.upperBound)"
        let kind = target != nil ? "-rig" : (format == "json" ? "-track" : "")
        panel.nameFieldStringValue = base + suffix + kind + "." + format
        let projection = target == nil ? S11Fit.source : fit
        if target != nil {
            panel.message = MorphRigMenu.exportMessage(fit:projection)
        } else {
            panel.message = String(localized:"Save the selected animation to a new file outside the capture.")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let source, url.resolvingSymlinksInPath().path.hasPrefix(source.resolvingSymlinksInPath().path + "/") {
            failure = String(localized:"Choose a new output file outside the capture bundle.")
            return
        }
        let take = capture
        exporting = true
        output = nil
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority:.userInitiated) {
                    try take.excerpt(chosen,rejectHolds:strict).write(to:url,rig:target,fit:projection)
                }.value
                output = url
            } catch { failure = error.localizedDescription }
        }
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

private struct CaptureDetails: View {
    let report: CaptureImportReport
    let seek: (Double) -> Void

    var body: some View {
        LazyVStack(alignment:.leading,spacing:6) {
            Divider()
            Text("Take details").font(.subheadline.weight(.medium))
            Text(verbatim:report.prompt).textSelection(.enabled)
            LabeledContent("Language",value:report.language)
            LabeledContent("Device",value:report.device)
            if !report.capabilities.isEmpty {
                LabeledContent("Sensors",value:report.capabilities.joined(separator:", "))
            } else {
                Text("No depth sensor reported").foregroundStyle(.secondary)
            }
            LabeledContent("Recorded frames",value:String(report.capturedFrames))
            LabeledContent("Frame rate",value:String(format:"%.2f Hz",report.captureRate))
            LabeledContent("Output frames at 60 Hz",value:String(report.outputFrames))
            LabeledContent("Emotion label",value:report.emotion)
            Text(LocalizedStringKey(report.emotionFromCapture ? "The prompt supplies the label. Recorded poses are unchanged." :
                    "No emotion label was recorded. The track uses neutral and keeps every measured pose."))
                .foregroundStyle(.secondary)
            Text("The track stores seed 0. No random gestures are added.").foregroundStyle(.secondary)
            LabeledContent("Timed words",value:String(report.words))
            Text(LocalizedStringKey(report.hasAudio ? "Includes 24 kHz audio" : "No recorded audio"))
            Divider()
            Text("Tracking quality").font(.subheadline.weight(.medium))
            LabeledContent("Untracked frames",value:String(report.untrackedFrames))
            LabeledContent("Dropped frames",value:String(report.droppedFrames))
            LabeledContent("Neutral head samples",value:String(report.neutralFrames))
            if report.neutralFrames == 0 {
                Label("The first tracked frame sets the head reference.",systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text("Head rotation is measured from the average neutral pose.").foregroundStyle(.secondary)
            }
            LabeledContent("Gaze corrections",value:String(report.gazeClamps))
            LabeledContent("Coefficient corrections",value:String(report.coefficientClamps))
            LabeledContent("Held intervals",value:String(report.gaps.count))
            if !report.gaps.isEmpty {
                Text("Select an interval to inspect a tracking gap longer than 100 ms.").foregroundStyle(.secondary)
                ForEach(report.gaps,id:\.start) { gap in
                    Button {
                        seek(gap.start)
                    } label: {
                        Label(String(format:"%.3f–%.3f s",gap.start,gap.end),systemImage:"forward.frame")
                    }.buttonStyle(.link)
                }
            }
            Divider()
            Text(verbatim:report.captureId).textSelection(.enabled).foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct CaptureRigStage: View {
    let capture: ImportedCapture
    let rig: FaceRig
    let fit: S11Fit
    private struct Request: Equatable {
        let time: Double?
        let fit: S11Fit
    }
    @Binding var time: Double
    let playing: Bool
    @Binding var camera: Camera
    let onError: @MainActor (String) -> Void
    @State private var preview: StudioKit.Preview?
    @State private var revision = 0

    var body: some View {
        Group {
            if let preview {
                OrbitViewport(mesh:preview.mesh,revision:revision,camera:$camera,onError:onError)
            } else { ProgressView() }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        // Scrubbing cancels obsolete jobs. During playback a heavy rig finishes
        // its current pose and samples the latest time, without queuing frames.
        .task(id:Request(time:playing ? nil : time,fit:fit)) {
            do {
                repeat {
                    let progress = time
                    let worker = Task.detached(priority:.userInitiated) { [capture,rig,fit] in
                        try capture.preview(rig:rig,time:progress,fit:fit)
                    }
                    let value = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: { worker.cancel() }
                    try Task.checkCancellation()
                    preview = value
                    revision += 1
                    if playing { try await Task.sleep(for:.milliseconds(16)) }
                } while playing && !Task.isCancelled
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
        }
    }
}
