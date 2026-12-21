import Foundation
import LauncherCore

/// Plan item 7 (0.6.0): README and user guide links resolve, screenshots exist, and the guide's status list matches `ServerStatusPresentation`.
/// Reads the source tree from the working directory, like the listing doc check.
func runDocsChecks() {
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    guard let readme = read("README.md") else { check("docs: README.md exists", false); return }
    guard let guide = read("docs/user-guide.md") else { check("docs: docs/user-guide.md exists", false); return }
    let listing = read("docs/listing-format.md") ?? ""

    // Every relative markdown link and image target exists (anchors and queries ignored).
    func relativeTargets(_ text: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"!?\[[^\]]*\]\(([^)\s]+)\)"#)
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let target = ns.substring(with: m.range(at: 1))
            if target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("mailto:") || target.hasPrefix("#") { return nil }
            return target.components(separatedBy: "#")[0].components(separatedBy: "?")[0]
        }
    }
    func missing(_ text: String, base: String) -> [String] {
        relativeTargets(text).filter { !FileManager.default.fileExists(atPath: base + $0) }
    }
    check("docs: README relative links resolve", missing(readme, base: "").isEmpty, "\(missing(readme, base: ""))")
    check("docs: user guide relative links resolve", missing(guide, base: "docs/").isEmpty, "\(missing(guide, base: "docs/"))")
    check("docs: listing format relative links resolve", missing(listing, base: "docs/").isEmpty, "\(missing(listing, base: "docs/"))")
    let shots = relativeTargets(guide).filter { $0.hasPrefix("images/") }
    check("docs: user guide shows at least three screenshots, each present", shots.count >= 3 && shots.allSatisfy { FileManager.default.fileExists(atPath: "docs/" + $0) }, "\(shots)")

    // The documented status list is the one the app shows: every state's label and dot shape appears in the guide.
    let now = Date()
    let states: [ServerStatus?] = ServerState.allCases.map { ServerStatus(state: $0) } + [nil]
    let shapeWords: [StatusSymbol: String] = [.circle: "filled circle", .halfCircle: "half circle", .diamond: "diamond", .cross: "cross", .hollow: "hollow circle"]
    for status in states {
        let p = ServerStatusPresentation(status: status, hostname: "h", checkedAt: nil, now: now)
        check("docs: guide lists status \"\(p.label)\" with its shape", guide.contains("**\(p.label)**") && guide.contains(shapeWords[p.symbol] ?? "?"), "\(p.symbol)")
    }
    check("docs: guide documents exactly the shapes the app has", Set(states.map { ServerStatusPresentation(status: $0, hostname: "h", checkedAt: nil, now: now).symbol }).count == shapeWords.count)

    // Content the plan requires.
    for topic in ["Play", "Edit", "Import", "Paste", "Choose file", "URL", "Directory", "listing", "cake.cfg.orig", "Refresh", "App Management",
                  "Client version mismatch", "Offline", "Troubleshooting"] {
        check("docs: user guide covers \"\(topic)\"", guide.contains(topic))
    }
    check("docs: README links the user guide and keeps the disclaimer and game credit",
          readme.contains("docs/user-guide.md") && readme.contains("## Disclaimer") && readme.contains(AppInfo.gameCredit) && readme.contains("not affiliated with"))
    check("docs: README keeps the first-run steps (quarantine and App Management)", readme.contains("com.apple.quarantine") && readme.contains("App Management"))
    check("docs: README states what the app is and the requirements", readme.contains("macOS 14") && readme.contains("Apple silicon"))
    check("docs: listing format links back to the user guide", listing.contains("user-guide.md"))
    // Client patching (0.7.0, #97): the guide says what it is, where files come from, and how to undo it.
    check("docs: guide has a Client patching section", guide.contains("## Client patching"))
    check("docs: guide says patch files come from the server operator and are installed over game files",
          guide.contains("published by the server's operator") && guide.contains("installed over the game's own files"))
    check("docs: guide says client patching can be restored", guide.contains("Restore original") && guide.contains("byte for byte"))
    check("docs: guide explains Apply server patch and the consent dialog", guide.contains("Apply server patch") && guide.contains("Cancel is the default"))
    check("docs: troubleshooting covers \"Error during update\"", guide.contains("Error during update"))
    check("docs: guide explains the Desktop-folder prompt is not part of the feature", guide.contains("Desktop folder") && guide.contains("not part of client patching"))
    check("docs: guide never tells the owner to reset the client update in game", !guide.lowercased().contains("reset client update"))
    check("docs: no doc names GenNetEng as an author", !(readme + guide).localizedCaseInsensitiveContains("by GenNetEng"))
    // 0.10.0 (#135, #126): the build is the server's label; a game started mid-swap is a residual window.
    check("docs: guide says the build shown is the server's own label and the hash identifies a patch",
          guide.contains("server's own label") && guide.contains("SHA-256 identifies"))
    check("docs: guide names the residual window of a game starting mid-swap",
          guide.contains("starts while") && guide.contains("being swapped"))
    check("docs: guide says Play stays blocked when the original files were not saved, and to reinstall the game",
          guide.contains("Play stays blocked") && guide.contains("original files were not saved") && guide.contains("reinstall the game"))
}

/// MVP 0.9.0 installer plan item 4 (#150): docs lead with the package, say how to uninstall and where data lives,
/// never send a package user to `xattr`, and `docs/releasing.md` lists both assets and the Welcome-text reminder.
func runInstallerDocsChecks() {
    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    let readme = read("README.md"), guide = read("docs/user-guide.md"), releasing = read("docs/releasing.md")
    let welcome = read("tools/installer/resources/welcome.html")
    let zipHeading = "### From the zip"
    let installStart = readme.range(of: "## Install from a release")
    let zipStart = readme.range(of: zipHeading)
    let packageText: String = {
        guard let s = installStart, let z = zipStart, s.upperBound < z.lowerBound else { return "" }
        return String(readme[s.upperBound..<z.lowerBound])
    }()
    check("installer docs: README has a package section before a zip section", !packageText.isEmpty)
    check("installer docs: README names the package filename pattern", packageText.contains("PTCGOLauncher-<version>-macos-arm64.pkg"))
    check("installer docs: README walks through Open Anyway", packageText.contains("Open Anyway") && packageText.contains("Privacy & Security"))
    check("installer docs: README says where it installs and to quit first", packageText.contains("/Applications") && packageText.localizedCaseInsensitiveContains("quit"))
    check("installer docs: README says how to uninstall (Trash, admin password, sudo fallback)",
          packageText.contains("Trash") && packageText.contains("administrator") && packageText.contains("sudo rm -rf /Applications/PTCGOLauncher.app"))
    check("installer docs: README gives the data folder and says uninstall keeps it",
          packageText.contains("~/Library/Application Support/PTCGOLauncher") && packageText.contains("keeps"))
    check("installer docs: no instruction tells a package user to run xattr (README package section, guide, Welcome text, releasing)",
          !packageText.contains("xattr") && !guide.contains("xattr") && !welcome.contains("xattr") && !releasing.contains("xattr"))
    check("installer docs: README keeps the zip route and its xattr fallback after the zip heading",
          zipStart.map { readme[$0.upperBound...].contains("xattr -dr com.apple.quarantine") } ?? false)
    check("installer docs: user guide points to the installer and Open Anyway", guide.contains("installer (`.pkg`)") && guide.contains("click **Open Anyway**"))
    check("installer docs: releasing.md lists the zip, the package and a .sha256 for each",
          releasing.contains("PTCGOLauncher-<version>-macos-arm64.zip") && releasing.contains("PTCGOLauncher-<version>-macos-arm64.pkg")
          && releasing.contains("`<file>.sha256` for each"))
    check("installer docs: releasing.md reminds to update the Welcome text if the installer is ever signed",
          releasing.contains("`tools/installer/resources/welcome.html`) says the installer is unsigned and not notarized"))
    // MVP 1.0.0 items 5 and 6: the first full release no longer calls itself a pre-release or beta.
    check("1.0.0: Welcome text still says the installer is unsigned and no longer says pre-release or beta",
          welcome.localizedCaseInsensitiveContains("unsigned") && !welcome.localizedCaseInsensitiveContains("pre-release") && !welcome.localizedCaseInsensitiveContains("beta"))
    check("1.0.0: README no longer calls releases beta builds",
          !readme.localizedCaseInsensitiveContains("beta") && !readme.localizedCaseInsensitiveContains("pre-release"))
    check("installer docs: Welcome text points to Open Anyway, not right-click",
          welcome.contains("Open Anyway") && !welcome.localizedCaseInsensitiveContains("right-click"))
}
