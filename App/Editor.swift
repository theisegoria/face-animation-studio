import AVFAudio
import SwiftUI
import StudioKit
import UniformTypeIdentifiers

private struct Request: Equatable {
    var project: Project
    var mode: Int
    var time: Double
    var rig: FaceRig?
    var fit: S11Fit
}

private struct ReferenceRequest: Equatable {
    let id: UUID
    let project: Project
}

/// The bake editor and captured-take viewer both attach a rig to one window.
struct MorphRigMenu: View {
    let rig: FaceRig?
    let rigName: String
    let rendererFailure: String?
    @Binding var playing: Bool
    @Binding var readingRig: Bool
    @Binding var fit: S11Fit
    /// Only the button that opens a rig, for its shortcut.
    var openOnly = false
    let select: (FaceRig?, String, Double) -> Void

    var body: some View {
        if openOnly { openItem.disabled(readingRig) } else { menu }
    }

    private var openItem: some View {
        Button("Open Morph Rig…") { chooseRig() }
            .keyboardShortcut("r",modifiers:[.command,.shift])
    }

    private var menu: some View {
        Menu("Morph Rig",systemImage:"cube") {
            openItem
            Button("Try Textured Bust · S-11") {
                if let example = Bundle.main.url(forResource: "S11", withExtension: "glb") {
                    attachRig(example, zoom: 1.22, fitContact: true)
                }
            }.disabled(Bundle.main.url(forResource: "S11", withExtension: "glb") == nil)
            Button("Try Sorrel") {
                if let example = Bundle.main.url(forResource:"Sorrel",withExtension:"gltf") {
                    attachRig(example,zoom:1.36)
                }
            }.disabled(Bundle.main.url(forResource:"Sorrel",withExtension:"gltf") == nil)
            Button("Try Channel Grid") {
                if let example = Bundle.main.url(forResource:"RigGrid",withExtension:"gltf") {
                    attachRig(example)
                }
            }.disabled(Bundle.main.url(forResource:"RigGrid",withExtension:"gltf") == nil)
            if let rig {
                Divider()
                Text(verbatim:rigName)
                Text("Session only")
                Text("52 channels mapped")
                if rig.supportsS11Contact {
                    Toggle("Fit S-11 Lip Contact", isOn: setting(\.lips))
                        .help("Fit the lips in the preview and rig export. Turn off to inspect the source weights.")
                    Toggle("Fit S-11 Blinks", isOn: setting(\.blinks))
                        .help("Close gaps between the eyelids during blinks in the preview and rig export. Turn off to inspect the source weights.")
                    Button("Export S-11 Contact Profile…") { saveProfile(rig) }
                        .help("Use the same lip and eyelid calibration for real-time playback in a game.")
                }
                if rig.summary.headJoint != nil { Text("Head joint mapped") }
                Text(verbatim:String(format:String(localized:"%d vertices · %d triangles"),
                                    rig.summary.vertices,rig.summary.triangles))
                if rendererFailure != nil { Text("Metal unavailable. Showing the schematic.") }
                Button("Remove Rig") {
                    playing = false
                    fit = .source
                    select(nil,"",1)
                }
            }
        }
        .help("Preview a local glTF or GLB without attaching it to the document.")
        .disabled(readingRig)
    }

    private func setting(_ path: WritableKeyPath<S11Fit,Bool>) -> Binding<Bool> {
        Binding(get:{ fit[keyPath:path] },set:{ value in
            playing = false
            fit[keyPath:path] = value
        })
    }

    private func chooseRig() {
        playing = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["gltf","glb"].map { UTType(filenameExtension:$0) ?? .data }
        panel.message = String(localized:"Choose a self-contained rig with all 52 named morph targets.")
        guard panel.runModal() == .OK,let url = panel.url else { return }
        attachRig(url)
    }

    private func saveProfile(_ target: FaceRig) {
        playing = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"facefit") ?? .data]
        panel.nameFieldStringValue = "S11.facefit"
        panel.message = String(localized:"Save a new profile for the bundled S-11 bust. The game chooses lip and blink fitting independently. No performance is included.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try target.exportContactProfile(to:url) }
        catch { showRigError(error) }
    }

    static func exportMessage(fit: S11Fit) -> String {
        let message = String(localized:"Save to a new file. It includes the rig, its embedded assets and its existing animations.")
        switch (fit.lips,fit.blinks) {
        case (true,true): return message + "\n" + String(localized:"S-11 lip contact and blinks will be fitted. The source track stays unchanged.")
        case (true,false): return message + "\n" + String(localized:"S-11 lip contact will be fitted. The source track stays unchanged.")
        case (false,true): return message + "\n" + String(localized:"S-11 blinks will be fitted. The source track stays unchanged.")
        case (false,false): return message
        }
    }

    private func attachRig(_ url: URL,zoom: Double = 1,fitContact: Bool = false) {
        playing = false
        readingRig = true
        Task {
            defer { readingRig = false }
            do {
                let candidate = try await Task.detached(priority:.userInitiated) {
                    try FaceRig(contentsOf:url)
                }.value
                fit = fitContact && candidate.supportsS11Contact ? .fitted : .source
                select(candidate,url.lastPathComponent,zoom)
            } catch {
                showRigError(error)
            }
        }
    }
}

@MainActor private func showRigError(_ error: any Error) {
    if let issue = error as? StudioError {
        let message = Bundle.main.localizedString(forKey:issue.message,value:issue.message,table:nil)
        NSAlert(error:StudioError(message)).runModal()
    } else {
        NSAlert(error:error).runModal()
    }
}

struct Editor: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var mode = 0
    @State private var rig: FaceRig?
    @State private var rigName = ""
    @State private var readingRig = false
    @State private var fit = S11Fit.source
    @State private var preview: StudioKit.Preview?
    @State private var revision = 0
    @State private var time = 0.0
    @State private var session: Engine.Session?
    @State private var playing = false
    @State private var camera = Camera()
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
    @State private var reference: ReferenceLane?
    @State private var referenceAudio = false
    @State private var reviewingAlignment = false
    @AppStorage("metrics") private var showMetrics = true
    @AppStorage("hints") private var hints = true

    private var seek: Binding<Double> {
        Binding(get: { time }, set: { value in
            playing = false
            time = min(1, max(0, value))
        })
    }

    private var request: Request {
        Request(project:document.project,mode:mode,time:mode == 0 ? 0 : time,rig:mode == 0 ? nil:rig,
                fit:mode != 0 ? fit : .source)
    }

    var body: some View {
        VStack(spacing: 0) {
            stage
            if let session, failure == nil {
                PerformanceTimeline(session: session, title: document.project.name, time: seek, chooseSpeech: chooseSpeech, reference: reference)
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
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("Stage", selection: $mode) {
                    Text("Schematic").tag(0)
                    Text(LocalizedStringKey(rig == nil ? "3D Mask" : "3D Rig")).tag(1)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button(LocalizedStringKey(playing ? "Pause" : "Play"),systemImage:playing ? "pause.fill" : "play.fill") { playing.toggle() }
                    .labelStyle(.titleAndIcon)
                    .primaryStudioAction().keyboardShortcut(.return,modifiers:.command)
                    .disabled(preview == nil || failure != nil)
                StudioHistoryButton(document:document)
                GameLinkButton(document:document)
                Menu("More", systemImage: "ellipsis.circle") { moreItems }
                Button("Inspector",systemImage:"sidebar.right") { inspector.toggle() }
            }
        }
        .background { menuShortcuts.hidden() }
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
        .sheet(isPresented:$reviewingAlignment) {
            if let reference {
                AlignmentSheet(capture:reference.capture,project:document.project) { progress in
                    seek.wrappedValue = progress
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Engine.inputExtensions.map { UTType(filenameExtension: $0) ?? .data }) { result in
            do {
                let url = try result.get()
                Task { await load(url) }
            } catch { failure = error.localizedDescription }
        }
        .task(id: request) { await refresh(request) }
        .task(id: playing) { if playing { await play() } }
        .task(id: reference.map { ReferenceRequest(id:$0.id,project:document.project) }) {
            await compareReference()
        }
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
        let voice = referenceAudio ? reference?.capture.speech : document.project.speechData
        if let data = voice, !muted {
            do {
                let speech = try AVAudioPlayer(data: data)
                if start < speech.duration {
                    speech.currentTime = start
                    guard speech.play() else { throw StudioError(String(localized: "Could not start speech playback.")) }
                    player = speech
                }
            } catch {
                playing = false
                NSAlert(error: error).runModal()
                return
            }
        }
        defer { player?.stop() }
        let clock = ContinuousClock()
        let began = clock.now
        await PlaybackDisplayLink.play(on: NSScreen.main, from: start / length, through: 1, position: { [player] in
            let elapsed = began.duration(to: clock.now).components
            let wallTime = start + Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
            let audioTime = player.flatMap { $0.isPlaying ? $0.currentTime : nil }
            return PlaybackClock.progress(wallTime: wallTime, audioTime: audioTime, duration: length)
        }) { progress in
            guard playing else { return }
            if progress >= 1 {
                time = 1
                playing = false
            } else if !busy || mode == 0 {
                time = progress
            }
        }
    }

    @ViewBuilder private var moreItems: some View {
        openItem
        speechMenu
        rigMenu()
        Section("Export") {
            Group {
                trackItem
                if let rig {
                    Button("Animated Rig (GLB)…") { save("glb",on:rig) }
                    Button("Animated Rig (glTF)…") { save("gltf",on:rig) }
                }
                Button("Mask Animation (GLB)…") { save("glb") }
                Button("Mask Animation (glTF)…") { save("gltf") }
                Button("Channel Table…") { save("csv") }
                Button("Track JSON…") { save("json") }
            }.disabled(exporting || failure != nil || preview == nil)
        }
    }

    /// SwiftUI finds no shortcut in a toolbar menu that is closed, so these items are in the window too, out of sight.
    @ViewBuilder private var menuShortcuts: some View {
        openItem
        rigMenu(openOnly:true)
        trackItem.disabled(exporting || failure != nil || preview == nil)
    }

    private var openItem: some View {
        Button("Open Line…",systemImage:"doc") { playing = false; importing = true }
            .keyboardShortcut("i",modifiers:[.command,.shift])
    }

    private var trackItem: some View {
        Button("Face Track…") { save("facetrack") }.keyboardShortcut("e", modifiers:.command)
    }

    private func rigMenu(openOnly: Bool = false) -> some View {
        MorphRigMenu(rig:rig,rigName:rigName,rendererFailure:rendererFailure,
                     playing:$playing,readingRig:$readingRig,fit:$fit,openOnly:openOnly) { candidate,name,zoom in
            rig = candidate
            rigName = name
            rendererFailure = nil
            camera = Camera(zoom:zoom)
            mode = candidate == nil ? 0 : 1
        }.disabled(exporting)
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
            Divider()
            Button("Reference Capture…", action: chooseReference)
            if let reference {
                Text(reference.name)
                Button("Review Alignment…") { playing = false; reviewingAlignment = true }
                if reference.capture.speech != nil {
                    Toggle("Play the Capture's Audio", isOn: $referenceAudio)
                        .onChange(of: referenceAudio) { playing = false }
                }
                Button("Remove Reference") {
                    playing = false
                    self.reference = nil
                    referenceAudio = false
                }
            }
        }
        .help("Attach a matching mono 24 kHz, 16-bit PCM WAV to this document.")
        .disabled(analysing)
    }

    /// Shows a take from Face Capture under the bake, and measures the bake against it.
    private func chooseReference() {
        playing = false
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.faceCapture]
        panel.message = String(localized: "Choose a capture of this line to compare the bake with.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let capture = try await Task.detached { try CaptureImport.read(url) }.value
                reference = ReferenceLane(capture: capture, name: url.deletingPathExtension().lastPathComponent)
                referenceAudio = false
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private func compareReference() async {
        guard let lane = reference else { return }
        let project = document.project
        reference?.comparison = nil
        reference?.failure = nil
        do {
            try await Task.sleep(for:.milliseconds(150))
            let worker = Task.detached(priority:.utility) { [capture = lane.capture] in
                try CaptureCompare.compare(capture,with:project)
            }
            let result = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled,reference?.id == lane.id,document.project == project else { return }
            reference?.comparison = result
        } catch {
            guard !Task.isCancelled,reference?.id == lane.id,document.project == project else { return }
            let message = error.localizedDescription
            reference?.failure = Bundle.main.localizedString(forKey:message,value:message,table:nil)
        }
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
                            StudioHUD(text: mode == 0 ? String(localized: "Stage · Schematic face, no asset needed") :
                                      (rig == nil ? String(localized:"Stage · 3D mask") : rigName+" · "+String(localized:"52 channels mapped")))
                        }
                        Group {
                            if mode == 0 { FaceSchematic(values:pose) }
                            else {
                                OrbitViewport(mesh:preview.mesh,revision:revision,camera:$camera) { message in
                                    rendererFailure = message
                                    if rig != nil { mode = 0 }
                                }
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
                Slider(value: seek, in: 0...1) { Text("Playback") }
                    .faceFrameNavigation(session?.frameClock,progress:seek)
                    .frame(maxWidth: 220)
                let length = preview?.duration ?? 0
                Text(String(format: String(localized: "%.2f / %.2f s"), time*length, length)).monospacedDigit()
            }
            if analysing { Text("Analysing…") }
            if busy || exporting || analysing || readingRig { ProgressView().controlSize(.small) }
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
                if let rig = input.rig {
                    return (current,try current.preview(rig:rig,time:input.time,fit:input.fit))
                }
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

    private func save(_ format: String,on target: FaceRig? = nil) {
        playing = false
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension:format) ?? .data]
        panel.nameFieldStringValue = document.project.name + (target == nil ? "." : "-rig.") + format
        let projection = target == nil ? S11Fit.source : fit
        if target != nil { panel.message = MorphRigMenu.exportMessage(fit:projection) }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let source = document.project
        exporting = true
        Task {
            defer { exporting = false }
            do {
                if let target {
                    try await Task.detached(priority: .userInitiated) {
                        try target.export(source,to:url,fit:projection)
                    }.value
                } else {
                    try await Engine.exportEditor(source, as: format, to: url) {
                        (document.configuration?.fileURL, document.history)
                    }
                }
                output = url
            } catch {
                if target != nil { showRigError(error) }
                else { NSAlert(error:error).runModal() }
            }
        }
    }
}
