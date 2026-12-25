import SwiftUI
import FaceCaptureCore

/// Captures on this phone, newest first.
struct LibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if !model.interrupted.isEmpty {
                    Section {
                        ForEach(model.interrupted) { take in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(take.prompt.text).font(.headline).lineLimit(2)
                                Text(detail(take)).font(.caption).foregroundStyle(.secondary)
                                Text(take.createdAt).font(.caption2).foregroundStyle(.secondary)
                                if model.recoveringID == take.id {
                                    ProgressView("Checking recording…")
                                } else {
                                    Button("Recover take", systemImage: "arrow.clockwise") {
                                        Task { await model.recover(take) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!model.canEditScript)
                                    .accessibilityIdentifier("recoverTake")
                                }
                            }
                        }
                    } header: {
                        Text("Interrupted saves")
                    } footer: {
                        Text("Recovery checks the recording and saves it separately. Your earlier takes stay in the Library.")
                    }
                }
                ForEach(model.takes) { take in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(take.prompt.text).font(.headline).lineLimit(2)
                        Text(detail(take)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            .accessibilityIdentifier("takeDetail")
                        HStack {
                            Text(take.createdAt).font(.caption2).foregroundStyle(.tertiary)
                            Spacer()
                            if model.link.canSend {
                                Button("Send to Mac", systemImage: "desktopcomputer") { Task { await model.link.send(take.url) } }
                                    .buttonStyle(.borderedProminent).controlSize(.small).disabled(model.link.sending)
                                    .accessibilityIdentifier("sendToMac")
                            }
                            ShareLink(item: take.url) { Label("Send", systemImage: "square.and.arrow.up") }
                                .buttonStyle(.bordered).controlSize(.small)
                                .accessibilityIdentifier("sendTake")
                        }
                    }
                    .swipeActions {
                        if !model.isRecording && !model.sealing {
                            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(take) }
                        }
                    }
                }
                if let status = model.link.failure ?? model.link.status, !model.takes.isEmpty {
                    Text(status).font(.caption).foregroundStyle(model.link.failure == nil ? Color.secondary : Color.red)
                }
                if model.takes.isEmpty && model.interrupted.isEmpty {
                    ContentUnavailableView("No captures", systemImage: "tray",
                                           description: Text("Takes you record appear here."))
                }
            }
            .navigationTitle("Library")
            .onAppear { model.refreshTakes() }
            .alert("Couldn’t recover take", isPresented: Binding(
                get: { model.recoveryError != nil }, set: { if !$0 { model.recoveryError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.recoveryError ?? "") }
        }
    }

    private func detail(_ take: TakeSummary) -> String {
        var parts = ["Line \(take.prompt.scriptLine ?? 0), take \(take.take ?? 1)",
                     String(format: "%.1f s", take.durationSeconds),
                     ByteCountFormatter.string(fromByteCount: Int64(take.bytes), countStyle: .file)]
        if !take.hasAudio { parts.append("no audio") }
        if take.hasWords { parts.append("words") }
        if take.droppedFrames > 0 { parts.append("\(take.droppedFrames) dropped") }
        return parts.joined(separator: " · ")
    }
}
