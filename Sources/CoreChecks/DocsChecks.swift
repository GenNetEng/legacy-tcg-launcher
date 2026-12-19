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
}
