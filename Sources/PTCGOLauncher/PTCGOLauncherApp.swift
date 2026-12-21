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
    @State private var showHowItWorks = false

    static var dataDirectory: URL {
        // Test/screenshot override so verification never touches real profiles.
        if let o = ProcessInfo.processInfo.environment["PTCGO_LAUNCHER_DATA"] { return URL(fileURLWithPath: o) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PTCGOLauncher")
    }

    var body: some Scene {
        Window(AppInfo.displayName, id: "main") {
            ContentView(model: model, showHowItWorks: $showHowItWorks)
                .frame(minWidth: 760, minHeight: 520)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About \(AppInfo.displayName)") { Self.showAbout() }
                Button("Check for Updates…") { Task { await model.checkForUpdates() } }
            }
            CommandGroup(replacing: .help) {
                Button(HelpLinks.all[0].title) { open("userGuide") }.keyboardShortcut("?", modifiers: .command)
                Button("How It Works…") { showHowItWorks = true }
                Divider()
                Button(HelpLinks.all[1].title + " ↗") { open("listingFormat") }
                Button(HelpLinks.all[2].title + " ↗") { openReportIssue() }
                Button(HelpLinks.all[3].title + " ↗") { open("disclaimer") }
            }
        }
    }

    private func openReportIssue() {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        NSWorkspace.shared.open(HelpLinks.reportIssueURL(appVersion: AppVersion.current(info: Bundle.main.infoDictionary),
                                                         macOS: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"))
    }

    private func open(_ id: String) { if let url = HelpLinks.url(id) { NSWorkspace.shared.open(url) } }

    /// The standard About panel: icon, name and version come from the bundle; credits carry the builder and the disclaimer.
    private static func showAbout() {
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        let credits = NSMutableAttributedString(string: AppInfo.aboutCredits + "\n\n", attributes: base)
        credits.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 11), range: (AppInfo.aboutCredits as NSString).range(of: AppInfo.builtBy))
        var link = base
        if let url = HelpLinks.url("userGuide") { link[.link] = url }
        credits.append(NSAttributedString(string: "User guide", attributes: link))
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: AppInfo.displayName, .credits: credits])
    }
}
