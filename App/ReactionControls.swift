import SwiftUI
import StudioKit
import UniformTypeIdentifiers

private extension ReactionKind {
    var label: LocalizedStringKey {
        switch self {
        case .startle: "Startle"
        case .flinch: "Flinch"
        case .painHit: "Pain hit"
        case .exertion: "Exertion"
        case .fear: "Fear"
        case .pain: "Pain"
        case .exhaustion: "Exhaustion"
        }
    }
}

struct ReactionControls: View {
    let document: StudioDocument
    @Binding var time: Double
    let duration: Double
    @Environment(\.undoManager) private var undo
    @State private var kind = ReactionKind.startle
    @State private var intensity = 1.0
    @State private var issue: String?

    private var events: [ReactionCue] { document.project.reactionCues ?? [] }
    private var style: ReactionStyle {
        document.project.reactionStyles?[kind.rawValue] ?? ReactionStyle(kind)
    }

    var body: some View {
        DisclosureGroup("Reactions") {
            VStack(alignment: .leading, spacing: 9) {
                Picker("Reaction", selection: $kind) {
                    ForEach(ReactionKind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                LabeledContent("Intensity", value: intensity.formatted(.percent)).monospacedDigit()
                Slider(value: $intensity, in: 0...1) { Text("Intensity") }.labelsHidden()
                LabeledContent("Playhead", value: clock(time * duration)).monospacedDigit()
                HStack {
                    Button("Add Cue", systemImage: "plus") { add(intensity) }
                        .disabled(intensity == 0 || duration == 0 || time >= 1)
                    if kind.sustained {
                        Button("Release") { add(0) }.disabled(duration == 0 || time >= 1)
                    }
                }
                if kind.sustained {
                    Text("A state lasts until you change or release it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("Envelope") {
                    VStack(spacing: 7) {
                        envelope("Onset", \.onset, 0...10)
                        if !kind.sustained { envelope("Hold", \.hold, 0...30) }
                        envelope("Decay", \.decay, 0...10)
                        if kind == .fear {
                            envelope("Blink multiplier", \.blinkRate, 1...4, rate: true)
                            envelope("Glance multiplier", \.saccadeRate, 1...4, rate: true)
                        }
                    }.padding(.top, 6)
                }
                Divider()
                HStack {
                    Button("Load Cues…", action: load)
                    Button("Try Demo") { update(ReactionCue.demo) }
                }
                if !events.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(events.enumerated()), id: \.offset) { index, cue in
                                HStack {
                                    Button {
                                        time = min(1, cue.time / max(duration, 0.001))
                                        kind = cue.kind
                                        intensity = cue.intensity
                                    } label: {
                                        HStack {
                                            Text(clock(cue.time)).monospacedDigit()
                                            Text(cue.kind.label).lineLimit(1)
                                            Spacer()
                                            Text(cue.intensity, format: .percent)
                                        }
                                    }.buttonStyle(.plain)
                                    Button("Remove Cue", systemImage: "minus.circle") {
                                        var cues = events
                                        guard cues.indices.contains(index) else { return }
                                        cues.remove(at: index)
                                        update(cues)
                                    }.labelStyle(.iconOnly)
                                }.font(.caption)
                            }
                        }
                    }.frame(height: min(126, CGFloat(events.count) * 26))
                    Button("Clear Cues") { update([]) }
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.caption)
                }
            }.padding(.top, 8).controlSize(.small)
        }
    }

    private func clock(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(3))) + " s"
    }

    private func envelope(_ title: LocalizedStringKey, _ key: WritableKeyPath<ReactionStyle, Double>,
                          _ limits: ClosedRange<Double>, rate: Bool = false) -> some View {
        let binding = Binding(get: { style[keyPath: key] }, set: { value in
            var all = document.project.reactionStyles ?? ReactionStyle.defaults
            var entry = style
            entry[keyPath: key] = value
            all[kind.rawValue] = entry
            var next = document.project
            next.reactionStyles = all
            do {
                try ReactionCue.validateTimeline(events, styles: all)
                document.change(next, undo: undo, name: String(localized: "Edit Envelope"))
                issue = nil
            } catch { issue = error.localizedDescription }
        })
        return HStack {
            Text(title)
            Spacer()
            Text(rate ? binding.wrappedValue.formatted(.number.precision(.fractionLength(2))) + "×" :
                    clock(binding.wrappedValue)).monospacedDigit()
            Stepper(title, value: binding, in: limits, step: rate ? 0.05 : 0.01).labelsHidden()
        }
    }

    private func add(_ level: Double) {
        let cue = ReactionCue(kind, time: time * duration, intensity: level)
        var cues = events
        cues.insert(cue, at: cues.firstIndex { $0.time > cue.time } ?? cues.endIndex)
        update(cues)
    }

    private func update(_ cues: [ReactionCue]) {
        var next = document.project
        next.reactionCues = cues.isEmpty ? nil : cues
        if !cues.isEmpty && next.reactionStyles == nil { next.reactionStyles = ReactionStyle.defaults }
        if cues.isEmpty && next.reactionStyles == ReactionStyle.defaults { next.reactionStyles = nil }
        do {
            try ReactionCue.validateTimeline(cues, styles: next.reactionStyles ?? [:])
            let position = time
            time = position
            document.change(next, undo: undo, name: String(localized: "Edit Reactions"))
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { update(try ReactionCue.read(Data(contentsOf: url))) }
        catch { issue = error.localizedDescription }
    }
}
