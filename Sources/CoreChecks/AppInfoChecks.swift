import Foundation
import LauncherCore

/// Plan items 1 and 2 (0.6.0, #82): one display name, About credits with the disclaimer, How It Works text, Help links.
func runAppInfoChecks() {
    check("appinfo: display name", AppInfo.displayName == "SparkLab's Legacy TCG Launcher", AppInfo.displayName)
    let all = (HelpLinks.all.map(\.title) + [AppInfo.displayName, AppInfo.builtBy, AppInfo.disclaimer, AppInfo.aboutCredits]
        + AppInfo.howItWorks.flatMap { [$0.title, $0.text] }).joined(separator: "\n")
    check("appinfo: no text names GenNetEng", !all.localizedCaseInsensitiveContains("GenNetEng"))
    check("appinfo: About credits name the builder", AppInfo.aboutCredits.contains("Built by SparkLab"))
    check("appinfo: About credits carry the disclaimer",
          AppInfo.aboutCredits.contains("Not affiliated with, endorsed by, or sponsored by The Pokémon Company International"))
    check("appinfo: disclaimer names the rights holders and says to bring your own game",
          ["The Pokémon Company International", "Nintendo", "Creatures Inc.", "GAME FREAK", "your own copy"].allSatisfy(AppInfo.disclaimer.contains))

    check("appinfo: game credit names the developer and publisher, in About credits",
          AppInfo.gameCredit.contains("Dire Wolf Digital") && AppInfo.gameCredit.contains("The Pokémon Company International")
          && AppInfo.aboutCredits.contains(AppInfo.gameCredit))

    let titles = AppInfo.howItWorks.map(\.title)
    check("appinfo: How It Works has unique non-empty rows",
          AppInfo.howItWorks.count == 5 && Set(titles).count == 5 && AppInfo.howItWorks.allSatisfy { !$0.title.isEmpty && !$0.text.isEmpty })
    let how = AppInfo.howItWorks.map(\.text).joined(separator: " ")
    check("appinfo: How It Works covers Play and the cake.cfg.orig rollback", how.contains("Play") && how.contains("cake.cfg.orig"))
    check("appinfo: How It Works says nothing connects until Play", how.contains("Nothing connects until you press Play"))

    let links = HelpLinks.all
    check("help links: five entries with unique non-empty titles",
          links.count == 5 && Set(links.map(\.title)).count == 5 && links.allSatisfy { !$0.title.isEmpty })
    let parsed = links.compactMap { URLComponents(string: $0.url) }
    check("help links: every URL is https on github.com under this repo, no query",
          parsed.count == links.count && parsed.allSatisfy {
              $0.scheme == "https" && $0.host == "github.com" && $0.path.hasPrefix("/GenNetEng/legacy-tcg-launcher")
              && $0.query == nil && $0.user == nil && ($0.fragment == nil || $0.fragment == "disclaimer" || $0.fragment == "updates")
          })
    check("help links: user guide, listing format, issues and disclaimer all present",
          Set(links.map(\.id)) == ["userGuide", "listingFormat", "reportIssue", "disclaimer", "updates"])
    check("help links: the listing format doc exists in the source tree", FileManager.default.fileExists(atPath: "docs/listing-format.md"))

    runReportIssueChecks()

    let script = (try? String(contentsOfFile: "build-app.sh", encoding: .utf8)) ?? ""
    check("build-app.sh: DISPLAY_NAME equals the display name and feeds the bundle name and display name",
          script.contains("DISPLAY_NAME=\"\(AppInfo.displayName)\"")
          && script.contains("<key>CFBundleName</key><string>$DISPLAY_NAME</string>")
          && script.contains("<key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>")
          && script.contains("BUNDLE_ID=\"local.ptcgo.PTCGOLauncher\""))

    let readme = (try? String(contentsOfFile: "README.md", encoding: .utf8)) ?? ""
    check("readme: title is the display name", readme.hasPrefix("# \(AppInfo.displayName)\n"), String(readme.prefix(60)))
    check("readme: has a Disclaimer heading (the Help link target)", readme.contains("\n## Disclaimer\n"))
    check("readme: carries the game credit", readme.contains(AppInfo.gameCredit))
}

/// Mockup C: the watermark scales with the hero, so it keeps the approved proportions at any window size.
func runWatermarkLayoutChecks() {
    let big = WatermarkLayout(heroSize: CGSize(width: 1100, height: 800))
    check("watermark: big hero, mark is about the hero height, capped at 70% of its width", big.size == 770, "\(big.size)")
    check("watermark: bleeds 20% off the right and 12% off the top-anchored bottom", big.dx == big.size * 0.2 && big.dy == big.size * 0.12)
    let tall = WatermarkLayout(heroSize: CGSize(width: 900, height: 1400))
    check("watermark: tall hero, width cap wins", tall.size == 630, "\(tall.size)")
    let small = WatermarkLayout(heroSize: CGSize(width: 480, height: 330))
    check("watermark: small hero never drops below 360 pt", small.size == 360, "\(small.size)")
    let zero = WatermarkLayout(heroSize: .zero)
    check("watermark: zero-size hero is safe", zero.size == 360)
    check("watermark: extends past the bottom edge of the hero", big.dy + big.size > 800, "\(big.dy + big.size)")
}

/// 0.13.0 plan tests 5 to 8 (#190): Report an Issue opens the issue form with the app and macOS versions prefilled.
func runReportIssueChecks() {
    let url = HelpLinks.reportIssueURL(appVersion: "0.13.0", macOS: "26.1.0")
    let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    let items = (comps?.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted()
    check("report issue: form template, app version and macOS version, nothing else in the query",
          items == ["macos=26.1.0", "template=bug_report.yml", "version=0.13.0"], items.joined(separator: "&"))
    check("report issue: stays on this repo's issues/new over https",
          comps?.scheme == "https" && comps?.host == "github.com" && comps?.path == "/GenNetEng/legacy-tcg-launcher/issues/new"
          && comps?.user == nil && comps?.fragment == nil, url.absoluteString)
    check("report issue: no version (development build) says dev",
          URLComponents(url: HelpLinks.reportIssueURL(appVersion: nil, macOS: "26.1.0"), resolvingAgainstBaseURL: false)?
              .queryItems?.first { $0.name == "version" }?.value == "dev")

    let form = (try? String(contentsOfFile: ".github/ISSUE_TEMPLATE/bug_report.yml", encoding: .utf8)) ?? ""
    let ids = form.split(separator: "\n").compactMap { line -> String? in
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("id: ") ? String(t.dropFirst(4)) : nil
    }
    check("report issue: form file has version and macos fields and the bug label",
          ids.contains("version") && ids.contains("macos") && form.contains("labels: [\"bug\"]") && form.contains("name:"), ids.joined(separator: ","))
    let config = (try? String(contentsOfFile: ".github/ISSUE_TEMPLATE/config.yml", encoding: .utf8)) ?? ""
    check("report issue: config allows blank issues and links the user guide",
          config.contains("blank_issues_enabled: true") && config.contains("docs/user-guide.md"))

    let hostile = HelpLinks.reportIssueURL(appVersion: "1.0 beta&x=1#frag", macOS: "26 ä/?=")
    let hc = URLComponents(url: hostile, resolvingAgainstBaseURL: false)
    check("report issue: spaces and symbols are percent-encoded and cannot add query items or a fragment",
          hc?.queryItems?.count == 3 && hc?.fragment == nil
          && hc?.queryItems?.first { $0.name == "version" }?.value == "1.0 beta&x=1#frag"
          && hc?.queryItems?.first { $0.name == "macos" }?.value == "26 ä/?=" && !hostile.absoluteString.contains(" "),
          hostile.absoluteString)
}
