import SwiftUI
import StudioKit

/// Builds a silent Japanese line from a kana reading and a chosen tempo.
struct KanaControls: View {
    let document: StudioDocument
    @Binding var time: Double
    @Environment(\.undoManager) private var undo
    @State private var editing = false
    @State private var text = ""
    @State private var perMora = true
    @State private var seconds = 0.15
    @State private var lead = 0.1
    @State private var tail = 0.2
    @State private var issue: String?

    private var summary: String? {
        guard let units = try? KanaTiming.units(text) else { return nil }
        let pauses = units.filter(\.isPause).count
        return String(localized: "\(units.count - pauses) morae · \(pauses) pauses")
    }

    var body: some View {
        DisclosureGroup("Kana timing") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Create a line from a Japanese reading without audio.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Create Line from Kana…") { issue = nil; editing = true }
            }.padding(.top, 6).controlSize(.small)
        }.sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Kana timing").font(.headline)
                Text("Enter the reading in hiragana or katakana. Use 、 and 。 for pauses and an apostrophe after an accented mora.")
                TextEditor(text: $text).font(.body).frame(minHeight: 105)
                if let summary { Text(summary).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                Picker("Timing", selection: $perMora) {
                    Text("Per mora").tag(true)
                    Text("Line duration").tag(false)
                }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of: perMora) { _, mora in seconds = mora ? 0.15 : 3 }
                HStack {
                    Text("Seconds")
                    TextField("Seconds", value: $seconds, format: .number.precision(.fractionLength(0...3)))
                        .labelsHidden().frame(width: 72)
                    Spacer()
                    Text("Lead silence")
                    TextField("Lead silence", value: $lead, format: .number.precision(.fractionLength(0...3)))
                        .labelsHidden().frame(width: 56)
                    Text("Tail silence")
                    TextField("Tail silence", value: $tail, format: .number.precision(.fractionLength(0...3)))
                        .labelsHidden().frame(width: 56)
                }
                Text("The new line replaces the current one and removes embedded speech and sentence text.")
                    .font(.caption).foregroundStyle(.secondary)
                if let issue { Text(issue).foregroundStyle(.red) }
                HStack {
                    Button("Try Demo") { text = "こんにちわ、みな'さん。\nいっぱい たべましょ'う。" }
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Create Line") { apply() }.keyboardShortcut(.defaultAction)
                }
            }.padding().frame(width: 520, height: 400)
        }
    }

    private func apply() {
        do {
            var next = try Engine.attachingSpeech(nil, named: nil, to: document.project)
            next.emotionText = nil
            next.input = try KanaTiming.line(kana: text, timing: perMora ? .mora(seconds) : .duration(seconds),
                                             lead: lead, tail: tail)
            next.inputName = "Kana.speech-info.json"
            next.language = "ja"
            _ = try Engine.Session(next)
            time = 0
            document.change(next, undo: undo, name: String(localized: "Create Line from Kana"))
            editing = false
        } catch { issue = error.localizedDescription }
    }
}
