import SwiftUI
import FaceCaptureCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var reviewed = [TakeSummary]()

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Picker("Audio rate", selection: $model.preferredRate) {
                        Text("Device default").tag(0)
                        Text("48 kHz").tag(48_000)
                        Text("44.1 kHz").tag(44_100)
                    }
                    Toggle("Find word times", isOn: $model.recogniseWords)
                    Toggle("Save face mesh", isOn: .constant(false)).disabled(true)
                    Toggle("Save video", isOn: .constant(false)).disabled(true)
                } header: { Text("Capture") } footer: {
                    Text("The audio rate applies the next time the camera starts. Word times are found on this iPhone. Face mesh and video are off: the capture format has no place for them yet.")
                }
                Section {
                    Toggle("Continue on Mac", isOn: $model.continueOnMac).accessibilityIdentifier("continueOnMac")
                } header: { Text("Handoff") } footer: {
                    Text("Off by default. When on, the Library offers Face Animation Studio on a Mac signed in to the same Apple Account, which then shows a pairing code. It works only when both apps are signed by the same developer team.")
                }
                Section("Storage") {
                    LabeledContent("Captures", value: "\(model.takes.count)")
                    LabeledContent("Storage used", value: ByteCountFormatter.string(
                        fromByteCount: Int64((model.takes + model.interrupted).reduce(0) { $0 + $1.bytes }),
                        countStyle: .file))
                        .accessibilityIdentifier("storageUsed")
                    if !model.interrupted.isEmpty {
                        LabeledContent("Interrupted saves", value: "\(model.interrupted.count)")
                        Text("Recover these in Library. Deleting saved captures leaves interrupted saves in place.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Delete saved captures", role: .destructive) {
                        reviewed = model.takes
                        confirming = true
                    }
                        .disabled(model.takes.isEmpty || !model.canManageTakes)
                        .accessibilityIdentifier("deleteAll")
                }
                if model.deleting { ProgressView("Deleting saved captures…") }
                if let error = model.libraryError {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
                Section("This iPhone") { CapabilityRows() }
                Section {
                    Button("Show the introduction again") { model.firstRunDone = false }
                } footer: {
                    Text("Captures are personal data. They stay on this iPhone until you share them.")
                }
            }
            .navigationTitle("Settings")
            .onAppear { model.refreshTakes() }
            .confirmationDialog("Delete the saved captures? This cannot be undone.", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button(role: .destructive) {
                    let selection = reviewed
                    Task { await model.delete(selection) }
                } label: {
                    if reviewed.count == 1 { Text("Delete 1 capture") }
                    else { Text("Delete \(reviewed.count) captures") }
                }
                .accessibilityIdentifier("confirmDeleteSaved")
            }
        }
    }
}
