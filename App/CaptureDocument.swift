import SwiftUI
import UniformTypeIdentifiers
import StudioKit

extension UTType {
    /// A take from Face Capture on iPhone. The iPhone app exports the type and this app imports it.
    static let faceCapture = UTType(importedAs: CaptureImport.typeIdentifier, conformingTo: .package)
}

/// A `.facecapture` bundle opened for viewing. It is validated and converted on open and never written back.
struct CaptureDocument: FileDocument {
    static let readableContentTypes = [UTType.faceCapture]
    static let writableContentTypes = [UTType]()
    let capture: ImportedCapture

    init(configuration: ReadConfiguration) throws {
        guard let entries = configuration.file.fileWrappers else { throw CocoaError(.fileReadCorruptFile) }
        var files = [String: Data]()
        for (name, wrapper) in entries where wrapper.isRegularFile {
            files[name] = wrapper.regularFileContents
        }
        guard let manifest = files.removeValue(forKey: "manifest.json") else {
            throw StudioError(String(localized:"The capture has no manifest.json."))
        }
        capture = try CaptureImport.read(manifest: manifest, files: files)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// File > Import Capture…
struct CaptureCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Pair iPhone…") { openWindow(id: "pair-iphone") }
            Button("Import Capture…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.faceCapture]
                panel.treatsFilePackagesAsDirectories = false
                panel.message = String(localized: "Choose a take from Face Capture on iPhone.")
                guard panel.runModal() == .OK, let url = panel.url else { return }
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSAlert(error: error).runModal() }
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }
}
