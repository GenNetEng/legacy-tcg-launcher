import Foundation

/// Client build numbers: what a server says is current versus what is installed. Advisory only;
/// anything unreadable is "unknown", never an error.
public enum ClientVersion {
    public enum Comparison: Equatable, Sendable {
        case match
        case mismatch(server: Int, installed: Int)
        case unknown
    }

    static let manifestKey = "LatestMacClientVersion"
    static let maxBuild = 1_000_000_000

    /// `LatestMacClientVersion` from a `/patch/manifest.json` body. Data only; nil unless it is a whole
    /// number in 1...maxBuild (not a bool, string or float).
    public static func serverBuild(fromManifest body: Data) -> Int? {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let n = obj[manifestKey] as? NSNumber,
              CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), d >= 1, d <= Double(maxBuild) else { return nil }
        return Int(d)
    }

    /// True when the manifest's `MacClientDownloadLink` is a non-empty https URL. Data only; the link itself is
    /// validated again, against the profile's host, when a patch is actually fetched.
    public static func patchLinkPublished(inManifest body: Data) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let link = obj["MacClientDownloadLink"] as? String, let url = URL(string: link) else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
    }

    /// Build = last dot-separated segment of the bundle version ("2.95.0.5815" gives 5815).
    public static func installedBuild(bundleVersion: String?) -> Int? {
        guard let v = bundleVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        let last = v.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        guard !last.isEmpty, last.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let n = Int(last), n >= 1, n <= maxBuild else { return nil }
        return n
    }

    /// Build of the game bundle at `bundle`: the installed server patch's marker when valid, else `Contents/Info.plist`. Nil when unreadable.
    public static func installedBuild(bundle: URL) -> Int? {
        if let marker = ClientMarker.read(GameBundle(root: bundle)) { return marker.build }
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }
        return installedBuild(bundleVersion: info["CFBundleVersion"] as? String)
    }

    public static func compare(server: Int?, installed: Int?) -> Comparison {
        guard let server, let installed else { return .unknown }
        return server == installed ? .match : .mismatch(server: server, installed: installed)
    }
}
