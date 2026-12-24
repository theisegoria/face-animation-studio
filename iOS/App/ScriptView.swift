import SwiftUI
import UniformTypeIdentifiers
import CompanionFormat
import FaceCaptureCore

/// The lines to read: paste or import them, set a language and an emotion, see which have takes.
struct ScriptView: View {
    @Environment(AppModel.self) private var model
    @State private var pasting = false
    @State private var importing = false
    @State private var pasted = ""
    @State private var failure: String?
    @State private var reading = false

    var body: some View {
        @Bindable var model = model
        let numbers = Dictionary(model.lines.enumerated().map { ($0.element.id, $0.offset + 1) },
                                 uniquingKeysWith: { first, _ in first })
        NavigationStack {
            List {
                if !model.canEditScript {
                    Label(model.sealing ? "Saving your take…" : "Stop recording in Capture to edit the script.",
                          systemImage: "lock")
                        .font(.callout)
                }
                ForEach($model.lines) { $line in
                    let number = numbers[line.id, default: 1]
                    let count = model.takeCount(line: number)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(number)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            TextField("Line", text: $line.text, axis: .vertical)
                        }
                        HStack {
                            Picker("Language", selection: $line.language) {
                                Text("English").tag("en")
                                Text("Japanese").tag("ja")
                            }.pickerStyle(.segmented).fixedSize()
                            Picker("Emotion", selection: $line.emotion) {
                                Text("No emotion").tag(String?.none)
                                ForEach(FaceCapture.emotions, id: \.self) { Text($0.capitalized).tag(String?.some($0)) }
                            }.labelsHidden()
                            Spacer()
                            Label(count == 0 ? "No takes" : count == 1 ? "1 take" : "\(count) takes",
                                  systemImage: count == 0 ? "circle" : "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(count == 0 ? Color.secondary : Color.green)
                                .accessibilityIdentifier("takes-\(number)")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button("Read", systemImage: "face.smiling") { model.lineIndex = number - 1 }.tint(.blue)
                    }
                }
                .onDelete { model.lines.remove(atOffsets: $0) }
                .onMove { model.lines.move(fromOffsets: $0, toOffset: $1) }
                if model.lines.isEmpty {
                    ContentUnavailableView("No lines", systemImage: "text.alignleft",
                                           description: Text("Paste or import the lines you want to read."))
                }
            }
            .navigationTitle("Script")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Paste lines", systemImage: "doc.on.clipboard") { pasted = ""; pasting = true }
                        .accessibilityIdentifier("pasteLines")
                    if reading { ProgressView().controlSize(.small) }
                    else { Button("Import", systemImage: "square.and.arrow.down") { importing = true } }
                    Button("Add line", systemImage: "plus") { model.lines.append(ScriptLine(text: "")) }
                        .disabled(model.lines.count >= Script.maximumLines)
                }
            }
            .sheet(isPresented: $pasting) {
                NavigationStack {
                    TextEditor(text: $pasted).padding(8).accessibilityIdentifier("pasteEditor")
                        .navigationTitle("One line each")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pasting = false } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Add") {
                                    do { try append(Script.lines(from: Data(pasted.utf8))); pasting = false }
                                    catch { failure = error.localizedDescription }
                                }
                                    .accessibilityIdentifier("pasteAdd")
                            }
                        }
                }.alert("Could not add lines", isPresented: errorVisible(inSheet: true)) {
                    Button("OK", role: .cancel) {}
                } message: { Text(failure ?? "") }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .json]) { result in
                reading = true
                Task {
                    defer { reading = false }
                    do {
                        let url = try result.get()
                        let lines = try await Task.detached(priority: .userInitiated) {
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            return try Script.lines(from: Data(contentsOf: url, options: .mappedIfSafe))
                        }.value
                        try append(lines)
                    } catch { failure = error.localizedDescription }
                }
            }
            .alert("Could not read the script", isPresented: errorVisible(inSheet: false)) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
        .disabled(!model.canEditScript)
    }

    private func errorVisible(inSheet: Bool) -> Binding<Bool> {
        Binding(get: { failure != nil && pasting == inSheet }, set: { if !$0 { failure = nil } })
    }

    private func append(_ lines: [ScriptLine]) throws {
        model.lines = try Script.appending(lines, to: model.lines)
    }
}
