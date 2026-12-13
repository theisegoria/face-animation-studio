import SwiftUI
import StudioKit

struct ArcControls: View {
    let document: StudioDocument
    @Binding var time: Double
    let duration: Double
    let arc: [EmotionSegment]
    @Environment(\.undoManager) private var undo
    @State private var editing = false
    @State private var text = ""
    @State private var up = ""
    @State private var down = ""
    @State private var issue: String?
    private var label: String { Engine.emotions[Int(document.project["emotion"].rounded())] }

    var body: some View {
        DisclosureGroup("Sentence intensity") {
            VStack(alignment:.leading,spacing:8) {
                Toggle("Use text arc",isOn:Binding(get:{ document.project.emotionText?.enabled == true },
                    set:{ enabled in
                        if enabled && document.project.emotionText == nil { begin(); return }
                        var next = document.project
                        next.emotionText?.enabled = enabled
                        document.change(next,undo:undo,name:String(localized:"Use text arc"))
                    }))
                HStack {
                    Button("Edit Text…") { begin() }
                    if document.project.emotionText != nil {
                        Button("Remove Text") {
                            var next = document.project
                            next.emotionText = nil
                            document.change(next,undo:undo,name:String(localized:"Remove Text"))
                        }
                    }
                }
                if document.project.emotionText?.enabled == true {
                    ForEach(Array(arc.enumerated()),id:\.offset) { _,entry in
                        Button {
                            if duration > 0 { time = (entry.start+entry.end)/(2*duration) }
                        } label: {
                            HStack {
                                Text(String(format:"%.2f–%.2f s",entry.start,entry.end))
                                Spacer()
                                Text(String(format:"×%.2f",entry.multiplier))
                            }
                        }.buttonStyle(.link).monospacedDigit()
                        Text(reason(entry.source)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.top,6).controlSize(.small)
        }.sheet(isPresented:$editing) {
            VStack(alignment:.leading,spacing:12) {
                Text("Sentence intensity").font(.headline)
                Text("Enter one sentence per spoken group. Separate groups with a pause in the phoneme track.")
                TextEditor(text:$text).font(.body).frame(minHeight:105)
                Text("The project saves this text. Exports contain only timing, gains and analysis status.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Words for this emotion")
                    Text(LocalizedStringKey(label.capitalized)).bold()
                }
                TextField("Intensifiers",text:$up)
                TextField("Softeners",text:$down)
                Text("Separate words with commas. Save Style keeps these word lists.").font(.caption)
                if let issue { Text(issue).foregroundStyle(.red) }
                HStack {
                    Button("Try Demo") { text = "I really love this.\nI am not happy." }
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Apply Arc") { apply() }.keyboardShortcut(.defaultAction)
                }
            }.padding().frame(width:480,height:430)
        }
    }

    private func reason(_ source: EmotionSegment.Source) -> LocalizedStringKey {
        switch source {
        case .sentiment: "Sentiment"
        case .sentimentAndLexicon: "Sentiment and word list"
        case .missingText: "Flat · No sentence text"
        case .missingAlignment: "Flat · Check sentence and pause counts"
        case .unsupportedLanguage: "Flat · Language unavailable on this Mac"
        case .scoreUnavailable: "Flat · No sentiment result"
        }
    }

    private func begin() {
        let words = document.project.emotionLexicons?[label] ?? .standard(for:document.project.language)
        up = words.intensifiers.joined(separator:", ")
        down = words.softeners.joined(separator:", ")
        text = document.project.emotionText?.text ?? ""
        issue = nil
        editing = true
    }

    private func apply() {
        func words(_ input: String) -> [String] {
            input.split(separator:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        var next = document.project
        next.emotionText = EmotionText(text)
        let lexicon = EmotionLexicon(intensifiers:words(up),softeners:words(down))
        var lexicons = next.emotionLexicons ?? [:]
        lexicons[label] = lexicon == .standard(for:next.language) ? nil : lexicon
        next.emotionLexicons = lexicons.isEmpty ? nil : lexicons
        do {
            try next.validateArc()
            document.change(next,undo:undo,name:String(localized:"Apply Arc"))
            editing = false
        } catch { issue = error.localizedDescription }
    }
}
