import Foundation

/// The app's name and the static text behind About, Help and How It Works. One source, UI-framework-free.
public enum AppInfo {
    public static let displayName = "SparkLab's Legacy TCG Launcher"
    public static let builtBy = "Built by SparkLab."
    /// Credit for the game this launcher serves. Sources: Dire Wolf Digital's own shutdown notice and Wikipedia (checked 2026-12-18).
    public static let gameCredit = "Pokémon Trading Card Game Online was developed by Dire Wolf Digital and published by The Pokémon Company International."
    public static let disclaimer = "An unofficial, fan-made macOS launcher. Not affiliated with, endorsed by, or sponsored by "
        + "The Pokémon Company International, The Pokémon Company, Nintendo, Creatures Inc., or GAME FREAK. "
        + "You must supply your own copy of the game."
    /// About panel credits (the User guide link is added by the UI).
    public static let aboutCredits = builtBy + "\n\n" + gameCredit + "\n\n" + disclaimer

    public struct Row: Equatable, Sendable { public let title: String; public let text: String }

    public static let howItWorks: [Row] = [
        Row(title: "Profile", text: "A saved server: the three values the game reads from its cake.cfg."),
        Row(title: "Play", text: "Writes those three lines into your game's cake.cfg and opens the game. Quit the game before switching."),
        Row(title: "Status dots", text: "Online, starting, no game port, offline or checking. Each has its own shape, so color is never the only clue."),
        Row(title: "Directory", text: "Add a listing URL to browse servers and add them as profiles. Nothing connects until you press Play."),
        Row(title: "Rollback", text: "The first Play keeps cake.cfg.orig next to cake.cfg. Restore it to undo."),
    ]
}

/// The Help menu's web pages. All on this repository's GitHub pages; opening one sends nothing from the app.
public enum HelpLinks {
    public struct Entry: Equatable, Sendable { public let id: String; public let title: String; public let url: String }

    public static let repo = "https://github.com/GenNetEng/legacy-tcg-launcher"

    public static let all: [Entry] = [
        Entry(id: "userGuide", title: "SparkLab Launcher Help", url: repo + "/blob/main/docs/user-guide.md"),
        Entry(id: "listingFormat", title: "Server Listing Format", url: repo + "/blob/main/docs/listing-format.md"),
        Entry(id: "reportIssue", title: "Report an Issue…", url: repo + "/issues/new"),
        Entry(id: "disclaimer", title: "Disclaimer", url: repo + "#disclaimer"),
        // Not a Help menu item: the update banner's "Why am I seeing this?" popover links here.
        Entry(id: "updates", title: "About update checks", url: repo + "/blob/main/docs/user-guide.md#updates"),
    ]

    /// Report an Issue: the issue form with the app and macOS versions prefilled. Nothing else is added (no profile, host or path).
    public static func reportIssueURL(appVersion: String?, macOS: String) -> URL {
        var c = URLComponents(string: repo + "/issues/new")!
        c.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "version", value: appVersion ?? "dev"),
            URLQueryItem(name: "macos", value: macOS),
        ]
        // URLComponents leaves "&", "+", "=" and "#" unescaped in query values; escape them so a value cannot add an item.
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#"))
        c.percentEncodedQuery = c.queryItems?.map {
            ($0.name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") + "="
                + (($0.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        return c.url!
    }

    public static func url(_ id: String) -> URL? { all.first { $0.id == id }.flatMap { URL(string: $0.url) } }
}

/// Size and offset of the Play hero's watermark (mockup C): about the hero's height, never wider than 70% of it, never under 360 pt,
/// anchored top-right and bleeding off the right and bottom edges.
public struct WatermarkLayout: Equatable, Sendable {
    public let size: Double
    public let dx: Double
    public let dy: Double

    public init(heroSize: CGSize) {
        size = max(360, min(Double(heroSize.height), Double(heroSize.width) * 0.7))
        dx = size * 0.2
        dy = size * 0.12
    }
}

/// Text of the update banner's "Why am I seeing this?" popover. The user guide's Updates section says the same.
public enum UpdateInfo {
    public static let whyTitle = "Why am I seeing this?"
    public static let whyReason = "A newer SparkLab release exists. Updates keep you secure and keep SparkLab a good neighbor to the servers you connect to."
    public static let whySent = "SparkLab checks at launch, and when you choose Check for Updates…, with one request to raw.githubusercontent.com. Nothing about you, your servers or your profiles is sent. "
        + "It never downloads or installs anything: View release opens the page in your browser."
    public static let fullExplanation = "Read the full explanation"
}
