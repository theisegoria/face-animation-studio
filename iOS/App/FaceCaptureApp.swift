import SwiftUI

@main struct FaceCaptureApp: App {
    @State private var model = AppModel(arguments: FaceCaptureApp.launchArguments)

    // Hosted tests also start the SwiftUI app before constructing their own
    // models. Give that first scene its own replay library and pairing state.
    private static var launchArguments: [String] {
        let process = ProcessInfo.processInfo
        let testing = process.environment["XCTestConfigurationFilePath"] != nil || process.environment["XCTestBundlePath"] != nil
        return process.arguments + (testing ? ["-replaySynthetic", "-resetState"] : [])
    }

    var body: some Scene {
        WindowGroup {
            RootView().environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = 0

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Capture", systemImage: "face.smiling", value: 0) { CaptureView() }
            Tab("Script", systemImage: "text.alignleft", value: 1) { ScriptView() }
            Tab("Library", systemImage: "tray.full", value: 2) { LibraryView() }
            Tab("Macs", systemImage: "desktopcomputer", value: 3) { MacsView() }
            Tab("Settings", systemImage: "gearshape", value: 4) { SettingsView() }
        }
        .tint(Color(red: 0.91, green: 0.27, blue: 0.42))
        .userActivity(LinkModel.handoffActivity, isActive: model.continueOnMac && tab == 2 && !model.takes.isEmpty) { activity in
            // Handoff carries only the line's text. The take itself goes over the paired link, with approval on the Mac.
            activity.title = "Send a take to Face Animation Studio"
            activity.isEligibleForHandoff = true
            activity.isEligibleForSearch = false
            activity.userInfo = ["prompt": model.takes.first?.prompt.text ?? ""]
        }
        .fullScreenCover(isPresented: Binding(get: { !model.firstRunDone }, set: { model.firstRunDone = !$0 })) {
            FirstRunView()
        }
    }
}
