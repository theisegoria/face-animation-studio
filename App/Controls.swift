import SwiftUI
import StudioKit
import UniformTypeIdentifiers

struct Controls: View {
    let document: StudioDocument
    @Binding var time: Double
    let duration: Double
    let arc: [EmotionSegment]
    @Environment(\.undoManager) private var undo
    @State private var token = "E"
    @State private var channel = "jawOpen"

    private func edit(_ key: String) -> Binding<Double> {
        Binding(get: { document.project[key] }, set: { value in
            var next = document.project
            next[key] = value
            document.change(next, undo: undo, name: "Change \(key)")
        })
    }

    private var language: Binding<String> {
        Binding(get: { document.project.language ?? "en" }, set: { value in
            var next = document.project
            next.language = value
            document.change(next, undo: undo, name: "Language")
        })
    }

    private var pose: Binding<Double> {
        Binding(get: {
            guard let i = FaceStyle.channels.firstIndex(of: channel) else { return 0 }
            return document.project.poseEdits?[token]?[channel] ?? FaceStyle.defaults[token]?[i] ?? 0
        }, set: { value in
            var next = document.project
            var edits = next.poseEdits ?? [:]
            edits[token, default: [:]][channel] = value
            next.poseEdits = edits
            document.change(next, undo: undo, name: "Edit \(token) pose")
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                heading("Emotion")
                emotions
                parameter("intensity","Intensity")
                ArcControls(document: document, time: $time, duration: duration, arc: arc)
                heading("Articulation")
                parameter("jaw","Jaw activity")
                parameter("lip","Lip activity")
                heading("Behavior")
                number("blink","Blink rate",0...60,unit: "/ min")
                number("seed","Seed",0...65535)
                Picker("Language",selection: language) {
                    Text("English").tag("en")
                    Text("Japanese").tag("ja")
                }.pickerStyle(.segmented).labelsHidden()
                KanaControls(document: document, time: $time)
                DisclosureGroup("Gaze and posture") {
                    parameter("gaze","Gaze variation")
                    parameter("head","Head motion")
                    gazeControls
                }
                ReactionControls(document: document, time: $time, duration: duration)
                Divider()
                DisclosureGroup("Pose tables") {
                    VStack(alignment: .leading,spacing: 8) {
                        Picker("Viseme",selection: $token) {
                            ForEach(FaceStyle.visemes,id:\.self) { Text($0).tag($0) }
                        }
                        Picker("Channel",selection: $channel) {
                            ForEach(FaceStyle.channels,id:\.self) { Text($0).tag($0) }
                        }.labelsHidden()
                        LabeledContent("Weight", value: pose.wrappedValue.formatted(.number.precision(.fractionLength(2))))
                        Slider(value: pose,in: 0...1) { Text("\(token) \(channel) weight") }.labelsHidden()
                        Button("Reset Viseme") {
                            var next = document.project
                            next.poseEdits?[token] = nil
                            document.change(next, undo: undo, name: "Reset Viseme")
                        }
                    }.padding(.top,8)
                }
                HStack {
                    Button("Open Style…") { handleStyle(saving: false) }
                    Button("Save Style…") { handleStyle(saving: true) }
                        .keyboardShortcut("s",modifiers:[.command,.option])
                }.controlSize(.small)
                Text("NPCVoice is not linked. Open a speech-info file and attach its spoken WAV.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Divider()
                HStack {
                    Button("Reset") {
                        var next = document.project
                        next.values = Project().values; next.poseEdits = nil; next.language = nil
                        next.gazeTargets = nil; next.gazeSettings = nil
                        next.reactionCues = nil; next.reactionStyles = nil
                        next.emotionText = nil; next.emotionLexicons = nil
                        document.change(next, undo: undo, name: "Reset performance")
                    }
                    if document.project.input != nil {
                        Button("Use Sample") { document.change(Project(),undo:undo,name:"Use Sample") }
                    }
                }.controlSize(.small)
            }.padding(Theme.Spacing.inspector).font(.callout)
        }
    }

    private var gazeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Moving targets").font(.headline)
            GazeKeyControls(document: document, time: $time, duration: duration)
            HStack {
                Button("Load Targets…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { changeTargets(try GazeSnapshot.read(Data(contentsOf: url))) }
                    catch { NSAlert(error: error).runModal() }
                }
                Button("Try Demo") { changeTargets(GazeSnapshot.demo) }
            }
            if let events = document.project.gazeTargets {
                Text("Targets override idle motion. Save a copy for version 0.2.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let pursuit = Binding<Double>(get: { document.project.gazeSettings?.pursuit ?? 30 }, set: { value in
                    var next = document.project
                    var settings = next.gazeSettings ?? GazeSettings()
                    settings.pursuit = value
                    next.gazeSettings = settings
                    document.change(next, undo: undo, name: String(localized: "Pursuit speed"))
                })
                LabeledContent("Pursuit speed", value: "\(Int(pursuit.wrappedValue))°/s")
                Slider(value: pursuit, in: 1...180, step: 1) { Text("Pursuit speed") }.labelsHidden()
                HStack {
                    Text(events.count, format: .number).monospacedDigit()
                    Text("snapshots")
                    Spacer()
                    Button("Clear Targets") { changeTargets(nil) }
                }
            }
        }.controlSize(.small)
    }

    private func changeTargets(_ events: [GazeSnapshot]?) {
        var next = document.project
        next.gazeTargets = events
        if events != nil && next.gazeSettings == nil { next.gazeSettings = GazeSettings() }
        if events == nil { next.gazeSettings = nil }
        document.change(next, undo: undo, name: String(localized: "Moving targets"))
    }

    private func heading(_ label: LocalizedStringKey) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(label).textCase(.uppercase).font(.caption.bold()).foregroundStyle(.secondary)
            Divider()
        }
    }

    private var emotions: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum: 82),spacing:5)],spacing:5) {
            ForEach(Engine.emotions,id:\.self) { name in
                let i = Engine.emotions.firstIndex(of:name) ?? 0
                let selected = Int(document.project["emotion"].rounded()) == i
                Button {
                    edit("emotion").wrappedValue = Double(i)
                } label: {
                    Text(LocalizedStringKey(name.capitalized)).font(.caption.weight(.medium))
                        .foregroundStyle(selected ? Theme.actionLabel : Theme.ink)
                        .frame(maxWidth:.infinity, minHeight:24)
                        .background(selected ? Theme.actionFill : .clear, in: Capsule())
                        .overlay(Capsule().stroke(selected ? Theme.actionFill : Theme.separator))
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityValue("\(i+1) of \(Engine.emotions.count)")
            }
        }.accessibilityElement(children:.contain).accessibilityLabel("Emotion")
    }

    private func parameter(_ key: String, _ title: LocalizedStringKey) -> some View {
        let control = Engine.controls.first { $0.key == key }!
        return VStack(spacing:4) {
            LabeledContent(title,value: document.project[key].formatted(.number.precision(.fractionLength(2))))
                .monospacedDigit()
            Slider(value: edit(key),in:control.range) { Text(title) }.labelsHidden().controlSize(.small)
        }
    }

    private func number(_ key: String, _ title: LocalizedStringKey, _ range: ClosedRange<Int>, unit: String = "") -> some View {
        let value = Binding<Int>(get:{ Int(document.project[key].rounded()) },set:{
            edit(key).wrappedValue = Double(min(range.upperBound,max(range.lowerBound,$0)))
        })
        return HStack(spacing:4) {
            Text(title)
            Spacer()
            TextField(title,value:value,format:.number.grouping(.never)).labelsHidden()
                .frame(width:56).monospacedDigit().multilineTextAlignment(.trailing)
                .accessibilityValue("\(value.wrappedValue) \(unit)")
            if !unit.isEmpty { Text(LocalizedStringKey(unit)).foregroundStyle(.secondary) }
            Stepper(title,value:value,in:range).labelsHidden().controlSize(.small)
        }
    }

    private func handleStyle(saving: Bool) {
        do {
            if saving {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "facestyle") ?? .data]
                panel.nameFieldStringValue = "Performance.facestyle"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try FaceStyle(project: document.project).save(to: url)
            } else {
                let panel = NSOpenPanel()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let next = try FaceStyle.applying(Data(contentsOf:url),to:document.project)
                document.change(next,undo:undo,name:"Apply Style")
            }
        } catch { NSAlert(error:error).runModal() }
    }
}
