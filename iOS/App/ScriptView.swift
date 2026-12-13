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

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                ForEach($model.lines) { $line in
                    let number = (model.lines.firstIndex { $0.id == line.id } ?? 0) + 1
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
                    Button("Import", systemImage: "square.and.arrow.down") { importing = true }
                    Button("Add line", systemImage: "plus") { model.lines.append(ScriptLine(text: "")) }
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
                                Button("Add") { add(Data(pasted.utf8)); pasting = false }
                                    .accessibilityIdentifier("pasteAdd")
                            }
                        }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .json]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    add(try Data(contentsOf: url))
                } catch { failure = error.localizedDescription }
            }
            .alert("Could not read the script", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
    }

    private func add(_ data: Data) {
        do { model.lines.append(contentsOf: try Script.lines(from: data)) }
        catch { failure = error.localizedDescription }
    }
}
