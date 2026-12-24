import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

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
                        fromByteCount: Int64(model.takes.reduce(0) { $0 + $1.bytes }), countStyle: .file))
                        .accessibilityIdentifier("storageUsed")
                    Button("Delete all captures", role: .destructive) { confirming = true }
                        .disabled(model.takes.isEmpty || model.isRecording || model.sealing)
                        .accessibilityIdentifier("deleteAll")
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
            .confirmationDialog("Delete every capture on this iPhone? This cannot be undone.", isPresented: $confirming,
                                titleVisibility: .visible) {
                Button("Delete \(model.takes.count) captures", role: .destructive) { model.deleteAll() }
            }
        }
    }
}
