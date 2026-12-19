import Foundation

/// The version label shown in the sidebar footer.
public enum AppVersion {
    /// "v0.3.0" from the bundle's short version string, "dev" when there is none (e.g. `swift run`).
    public static func label(info: [String: Any]?) -> String {
        guard let v = (info?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return "dev" }
        return "v\(v)"
    }

    /// The bare version ("0.8.0") from the bundle, nil when there is none or it is blank (a development build).
    public static func current(info: [String: Any]?) -> String? {
        guard let v = (info?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }
}
