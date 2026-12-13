import SwiftUI
import UniformTypeIdentifiers
import StudioKit

@main struct StudioApp: App {
    var body: some Scene {
        DocumentGroup { (document: StudioDocument) in
            Editor(document: document)
                .studioHistory(document)
                .frame(minWidth: 900, minHeight: 600)
        } makeDocument: { configuration, _ in StudioDocument(configuration: configuration) }
        .defaultSize(width: 1000, height: 640)
        .commands { InspectorCommands(); StudioCommands(); CaptureCommands() }
        DocumentGroup(viewing: CaptureDocument.self) { file in
            CaptureViewer(document: file.document, source: file.fileURL)
                .frame(minWidth: 760, minHeight: 520)
        }
        Window("Pair iPhone", id: "pair-iphone") {
            PairingView()
                .onContinueUserActivity(CompanionLinkModel.handoffActivity) { activity in
                    let line = activity.userInfo?["prompt"] as? String ?? ""
                    CompanionLinkModel.shared.handoffNote = String(localized: "Handoff from Face Capture: scan this code on the iPhone to send \"\(line)\".")
                }
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [CompanionLinkModel.handoffActivity])
        Settings {
            Form {
                Toggle("Show viewport metrics", isOn: $showMetrics)
                Toggle("Show interaction hints", isOn: $hints)
            }.padding(24).frame(width: 330)
        }
    }
    @AppStorage("metrics") private var showMetrics = true
    @AppStorage("hints") private var hints = true
}

extension Color {
    static let studio = Color(red: Double(Studio.accent >> 16) / 255, green: Double(Studio.accent >> 8 & 255) / 255, blue: Double(Studio.accent & 255) / 255)
}
