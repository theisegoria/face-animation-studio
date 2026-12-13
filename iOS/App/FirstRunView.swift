import SwiftUI

/// What the app records, where it goes, and what this phone can do.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                Section("What Face Capture records") {
                    Label("52 face coefficients, head pose and eye direction from ARKit, at the camera rate", systemImage: "face.dashed")
                    Label("Your voice while you read each line", systemImage: "waveform")
                    Label("The line you read, and when each word was spoken", systemImage: "text.quote")
                    Label("No video and no face mesh are saved", systemImage: "video.slash")
                }
                Section("Where it goes") {
                    Label("Captures stay in this app's Documents folder, readable only while the iPhone is unlocked", systemImage: "lock.iphone")
                    Label("A capture leaves this iPhone only when you share it or send it to a Mac you paired", systemImage: "square.and.arrow.up")
                    Label("No analytics, no location, no cloud", systemImage: "hand.raised")
                }
                Section("Privacy") {
                    Text("A recording of your face and voice is personal data. Anyone you give a capture to can see how your face moved and hear what you said. Delete captures in Library or Settings when you no longer need them.")
                        .font(.callout)
                }
                Section("This iPhone") {
                    CapabilityRows()
                }
            }
            .navigationTitle("Face Capture")
            .safeAreaInset(edge: .bottom) {
                Button("Continue") { model.firstRunDone = true }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .accessibilityIdentifier("firstRunContinue")
                    .padding()
            }
        }
    }
}

struct CapabilityRows: View {
    var body: some View {
        row("Face tracking", DeviceFacts.tracksFaces)
        row("TrueDepth", DeviceFacts.hasTrueDepth)
        row("LiDAR", DeviceFacts.hasLiDAR)
        LabeledContent("Model", value: DeviceFacts.model)
    }

    private func row(_ name: LocalizedStringKey, _ present: Bool) -> some View {
        LabeledContent(name) {
            Label(present ? "Yes" : "No", systemImage: present ? "checkmark.circle.fill" : "xmark.circle")
                .foregroundStyle(present ? Color.green : Color.secondary)
        }
    }
}
