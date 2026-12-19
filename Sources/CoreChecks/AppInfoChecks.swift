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
    check("help links: four entries with unique non-empty titles",
          links.count == 4 && Set(links.map(\.title)).count == 4 && links.allSatisfy { !$0.title.isEmpty })
    let parsed = links.compactMap { URLComponents(string: $0.url) }
    check("help links: every URL is https on github.com under this repo, no query",
          parsed.count == links.count && parsed.allSatisfy {
              $0.scheme == "https" && $0.host == "github.com" && $0.path.hasPrefix("/GenNetEng/legacy-tcg-launcher")
              && $0.query == nil && $0.user == nil && ($0.fragment == nil || $0.fragment == "disclaimer")
          })
    check("help links: user guide, listing format, issues and disclaimer all present",
          Set(links.map(\.id)) == ["userGuide", "listingFormat", "reportIssue", "disclaimer"])
    check("help links: the listing format doc exists in the source tree", FileManager.default.fileExists(atPath: "docs/listing-format.md"))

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
