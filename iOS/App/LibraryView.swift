import SwiftUI
import UIKit
import FaceCaptureCore

/// Captures on this phone, newest first.
struct LibraryView: View {
    @Environment(AppModel.self) private var model

    @State private var reviewing: TakeSummary?
    @State private var sharing: TakeSnapshot?
    @State private var request: ShareRequest?

    private struct ShareRequest: Equatable {
        let take: TakeSummary
        let toMac: Bool
    }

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
                        Text(take.createdAt).font(.caption2).foregroundStyle(.secondary)
                        if model.preparingID == take.id {
                            ProgressView("Checking files…")
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack { actions(take) }
                                VStack(alignment: .leading) { actions(take) }
                            }
                            .disabled(!model.canManageTakes)
                        }
                    }
                    .swipeActions {
                        if model.canManageTakes {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                Task { await model.delete([take]) }
                            }
                        }
                    }
                }
                if model.deleting { ProgressView("Deleting…") }
                if let error = model.libraryError {
                    Text(error).font(.footnote).foregroundStyle(.red)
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
            .sheet(item: $reviewing) { take in
                TakeReviewView(library: model.library, take: take)
            }
            .sheet(item: $sharing) { copy in
                TakeShareSheet(copy: copy)
            }
            .task(id: request) {
                guard let current = request else { return }
                defer { if current == request { request = nil } }
                guard let copy = await model.prepareShare(current.take), !Task.isCancelled else { return }
                if current.toMac {
                    defer { withExtendedLifetime(copy) {} }
                    await model.link.send(copy.url)
                } else {
                    sharing = copy
                }
            }
            .alert("Couldn’t recover take", isPresented: Binding(
                get: { model.recoveryError != nil }, set: { if !$0 { model.recoveryError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.recoveryError ?? "") }
        }
    }

    @ViewBuilder
    private func actions(_ take: TakeSummary) -> some View {
        Button("Review", systemImage: "play.circle") { reviewing = take }
            .buttonStyle(.borderedProminent).accessibilityIdentifier("reviewTake")
        if model.link.canSend {
            Button("Send to Mac", systemImage: "desktopcomputer") {
                request = ShareRequest(take: take, toMac: true)
            }
            .buttonStyle(.bordered).accessibilityIdentifier("sendToMac")
        }
        Button("Send", systemImage: "square.and.arrow.up") {
            request = ShareRequest(take: take, toMac: false)
        }
        .buttonStyle(.bordered).accessibilityIdentifier("sendTake")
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

/// The activity controller can read the folder after presentation. Retain the
/// checked copy through completion, including when the recipient cancels.
private struct TakeShareSheet: UIViewControllerRepresentable {
    let copy: TakeSnapshot

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [copy.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [copy] _, _, _, _ in withExtendedLifetime(copy) {} }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
