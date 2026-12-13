import AVFAudio
import SwiftUI
import StudioKit
import UniformTypeIdentifiers

private struct Request: Equatable {
    var project: Project
    var mode: Int
    var time: Double
}

struct Editor: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var mode = 0
    @State private var preview: StudioKit.Preview?
    @State private var revision = 0
    @State private var time = 0.0
    @State private var session: Engine.Session?
    @State private var playing = false
    @State private var camera = Camera()
    @State private var dragStart: Camera?
    @SceneStorage("showInspector") private var inspector = true
    @State private var allChannels = false
    @State private var importing = false
    @State private var failure: String?
    @State private var rendererFailure: String?
    @State private var output: URL?
    @State private var exporting = false
    @State private var analysing = false
    @State private var muted = false
    @State private var busy = false
    @AppStorage("metrics") private var showMetrics = true
    @AppStorage("hints") private var hints = true

    private var seek: Binding<Double> {
        Binding(get: { time }, set: { value in
            playing = false
            time = min(1, max(0, value))
        })
    }

    private var request: Request { Request(project: document.project, mode: mode, time: mode == 0 ? 0 : time) }

    var body: some View {
        VStack(spacing: 0) {
            stage
            if let session, failure == nil {
                PerformanceTimeline(session: session, title: document.project.name, time: seek, chooseSpeech: chooseSpeech)
                    .padding(.horizontal,14).padding(.vertical,8)
                Divider()
            }
            statusBar
        }
        .navigationSubtitle(document.project.inputName ?? "hello_there.speech-info.json")
        .inspector(isPresented: $inspector) {
            Controls(document: document, time: seek, duration: session?.duration ?? 0, arc: session?.emotionArc ?? [])
                .inspectorColumnWidth(min: 226, ideal: Theme.Size.inspector, max: 355)
        }
        .toolbar {
            ToolbarItem { GameLinkButton(document:document) }
            ToolbarItem { StudioHistoryButton(document:document) }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Open Line…",systemImage:"doc") { playing = false; importing = true }
                    .keyboardShortcut("i",modifiers:[.command,.shift])
                speechMenu
                Menu("Export", systemImage: "square.and.arrow.up") {
                    Button("Face Track…") { save("facetrack") }.keyboardShortcut("e", modifiers:.command)
                    Button("glTF Animation…") { save("gltf") }
                    Button("Channel Table…") { save("csv") }
                    Button("Track JSON…") { save("json") }
                }.disabled(exporting || failure != nil || preview == nil)
                Button("Inspector",systemImage:"sidebar.right") { inspector.toggle() }
                Picker("Stage", selection: $mode) {
                    Text("Schematic").tag(0)
                    Text("3D Mask").tag(1)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button(LocalizedStringKey(playing ? "Pause" : "Play"),systemImage:playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .primaryStudioAction().keyboardShortcut(.return,modifiers:.command)
                    .disabled(preview == nil || failure != nil)
            }
        }
        .sheet(isPresented:$allChannels) {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text("All 52 channels").font(.headline)
                    Spacer()
                    Button("Done") { allChannels = false }.keyboardShortcut(.defaultAction)
                }
                if let session {
                    let pose = session.pose(at:time)
                    ScrollView {
                        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                            ForEach(FaceStyle.channels,id:\.self) { name in ChannelMeter(name:name,values:pose).padding(.horizontal,6) }
                        }
                    }
                }
            }.padding(20).frame(width:550,height:500)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Engine.inputExtensions.map { UTType(filenameExtension: $0) ?? .data }) { result in
            do {
                let url = try result.get()
                Task { await load(url) }
            } catch { failure = error.localizedDescription }
        }
        .task(id: request) { await refresh(request) }
        .task(id: playing) { if playing { await play() } }
        .onChange(of: document.project) {
            playing = false
            output = nil
        }
        .onDisappear { playing = false }
        .tint(Color.studio)
    }


    private func play() async {
        guard let preview, preview.duration > 0 else { playing = false; return }
        if time >= 1 { time = 0 }
        let length = preview.duration
        let start = time * length
        var player: AVAudioPlayer?
        if let data = document.project.speechData, !muted {
            do {
                let speech = try AVAudioPlayer(data: data)
                speech.currentTime = min(start, speech.duration)
                guard speech.play() else { throw StudioError(String(localized: "Could not start speech playback.")) }
                player = speech
            } catch {
                playing = false
                NSAlert(error: error).runModal()
                return
            }
        }
        defer { player?.stop() }
        let clock = ContinuousClock()
        let began = clock.now
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(mode == 0 ? 8 : 16)) } catch { return }
            let elapsed = began.duration(to: clock.now).components
            let wallTime = start + Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            let audioTime = player.flatMap { $0.isPlaying ? $0.currentTime : nil }
            let progress = PlaybackClock.progress(wallTime: wallTime, audioTime: audioTime, duration: length)
            if progress >= 1 {
                time = 1
                playing = false
                break
            }
            if !busy || mode == 0 { time = progress }
        }
    }

    private var speechMenu: some View {
        Menu("Speech", systemImage: document.project.speechData == nil ? "waveform" : "waveform.badge.checkmark") {
            Button("Embed Spoken WAV…", action: chooseSpeech)
            if let name = document.project.speechName {
                Divider()
                Text(name)
                Toggle("Mute Preview", isOn: $muted)
                    .onChange(of: muted) { playing = false }
                Button("Remove Speech") {
                    if let next = try? Engine.attachingSpeech(nil, named: nil, to: document.project) {
                        document.change(next, undo: undo, name: "Remove Speech")
                    }
                }
            }
        }
        .help("Attach a matching mono 24 kHz, 16-bit PCM WAV to this document.")
        .disabled(analysing)
    }

    private func chooseSpeech() {
        playing = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.message = String(localized: "Embed a matching 24 kHz mono PCM16 spoken line in the project.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = document.project
        analysing = true
        Task {
            defer { analysing = false }
            do {
                let updated = try await Task.detached(priority: .userInitiated) {
                    let scope = url.startAccessingSecurityScopedResource()
                    defer { if scope { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return try Engine.attachingSpeech(data, named: url.lastPathComponent, to: source)
                }.value
                guard document.project == source else {
                    throw StudioError(String(localized: "The line changed during analysis. Attach the matching speech again."))
                }
                document.change(updated, undo: undo, name: "Embed Speech")
                muted = false
                time = 0
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private var stage: some View {
        ZStack {
            Theme.viewportBackground
            if let issue = failure ?? (mode == 1 ? rendererFailure : nil) {
                ContentUnavailableView("Preview unavailable",systemImage:"exclamationmark.triangle",description:Text(LocalizedStringKey(issue)))
                    .environment(\.colorScheme,.dark)
            } else if let session, let preview {
                let pose = session.pose(at:time)
                let description = session.description(at:time).components(separatedBy: ", ").map {
                    Bundle.main.localizedString(forKey: $0, value: $0, table: nil)
                }.joined(separator: " · ")
                HStack(spacing:8) {
                    VStack(alignment:.leading,spacing:6) {
                        if showMetrics {
                            StudioHUD(text: mode == 0 ? String(localized: "Stage · Schematic face, no asset needed") : String(localized: "Stage · 3D mask"))
                        }
                        Group {
                            if mode == 0 { FaceSchematic(values:pose) }
                            else {
                                Viewport(mesh:preview.mesh,revision:revision,camera:camera) { rendererFailure = $0 }
                                    .gesture(DragGesture().onChanged { value in
                                        let start = dragStart ?? camera
                                        dragStart = start
                                        camera.yaw = start.yaw + value.translation.width * 0.008
                                        camera.pitch = max(-1.55,min(1.55,start.pitch+value.translation.height*0.008))
                                    }.onEnded { _ in dragStart = nil })
                                    .onTapGesture(count:2) { camera = Camera() }
                            }
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                            .accessibilityElement(children:.ignore).accessibilityLabel(description)
                        Label(description,systemImage:"person.wave.2").font(.caption).foregroundStyle(Theme.hudText)
                            .accessibilityHidden(true)
                    }.padding(.vertical,6)
                    ScrollView {
                        ChannelMeters(values:pose,all:$allChannels)
                    }.frame(width:190)
                }.padding(Theme.Spacing.inspector)
            } else { ProgressView().controlSize(.large) }
        }.clipShape(RoundedRectangle(cornerRadius:Theme.Radius.viewportPanel))
            .padding(Theme.Spacing.content)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if Workspace.animated {
                Button(LocalizedStringKey(playing ? "Pause" : "Play"), systemImage: playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: [])
                    .disabled(preview == nil || failure != nil)
                Button("Return to Start", systemImage: "backward.end.fill") { seek.wrappedValue = 0 }
                    .labelStyle(.iconOnly)
                Slider(value: seek, in: 0...1) { Text("Playback") }.frame(maxWidth: 220)
                let length = preview?.duration ?? 0
                Text(String(format: String(localized: "%.2f / %.2f s"), time*length, length)).monospacedDigit()
            }
            if analysing { Text("Analysing…") }
            if busy || exporting || analysing { ProgressView().controlSize(.small) }
            if exporting { Text("Exporting…") }
            else if let output {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
            Spacer()
            if mode == 1 {
                Button("Reset Camera",systemImage:"viewfinder") { camera = Camera() }
                    .labelStyle(.iconOnly).keyboardShortcut("0",modifiers:.command)
                Slider(value: $camera.zoom, in: 0.35...3) { Text("Zoom") }.frame(width: 110)
                Text(camera.zoom, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
        }.font(.callout).controlSize(.small).padding(.horizontal, 16).frame(height: 42)
    }

    private func refresh(_ input: Request) async {
        busy = true
        do {
            if !playing { try await Task.sleep(for: .milliseconds(65)) }
            let cached = session?.project == input.project ? session : nil
            let job = Task.detached(priority: .userInitiated) {
                let current = try cached ?? Engine.Session(input.project)
                try Task.checkCancellation()
                return (current, current.preview(mode: 0, time: input.time))
            }
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            try Task.checkCancellation()
            session = result.0
            preview = result.1
            revision += 1
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
            preview = nil
            playing = false
        }
        busy = false
    }

    private func load(_ url: URL) async {
        do {
            let data = try await Task.detached {
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            var next = document.project
            next = try Engine.attachingSpeech(nil, named: nil, to: next)
            next.emotionText = nil
            next.input = data
            next.inputName = url.lastPathComponent
            next.name = url.deletingPathExtension().lastPathComponent
            let imported = next
            let checked = try await Task.detached { try Engine.Session(imported) }.value
            session = checked
            time = 0
            document.change(imported, undo: undo, name: "Import")
        } catch { NSAlert(error: error).runModal() }
    }

    private func save(_ format: String) {
        playing = false
        let panel = NSSavePanel()
        panel.nameFieldStringValue = document.project.name + "." + format
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = document.project
        exporting = true
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) { try Engine.export(source, as: format, to: url) }.value
                output = url
            } catch { NSAlert(error: error).runModal() }
        }
    }
}
