import AppKit
import LauncherCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Running from `swift run` (no .app bundle): become a regular, focusable app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PTCGOLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = LauncherModel(directory: PTCGOLauncherApp.dataDirectory)

    static var dataDirectory: URL {
        // Test/screenshot override so verification never touches real profiles.
        if let o = ProcessInfo.processInfo.environment["PTCGO_LAUNCHER_DATA"] { return URL(fileURLWithPath: o) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PTCGOLauncher")
    }

    var body: some Scene {
        Window("GenNetEng's Legacy TCG Launcher", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 760, minHeight: 520)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 900, height: 600)
    }
}
