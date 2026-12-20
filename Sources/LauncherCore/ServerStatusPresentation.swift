import Foundation

public enum StatusSymbol: Equatable, Sendable { case circle, halfCircle, diamond, cross, hollow }
public enum StatusTint: Equatable, Sendable { case online, warning, offline, neutral }

public struct VersionWarning: Equatable, Sendable {
    public var title: String
    public var summary: String
    public var note: String
    public var accessibilityLabel: String
}

/// Everything the Play tab and sidebar show about a server, as plain values. No UI types.
public struct ServerStatusPresentation: Equatable, Sendable {
    public var label: String
    public var symbol: StatusSymbol
    public var tint: StatusTint
    public var accessibilityLabel: String
    public var latencyText: String
    public var portText: String
    public var hostText: String
    public var lastCheckedText: String
    public var reasonText: String?
    /// Second line under `reasonText`. Nil when the server was never contacted, so "did not answer" never shows then.
    public var reasonNote: String?
    /// True when the reason is a failure (red box); false for a neutral notice such as a blocked URL.
    public var reasonIsError: Bool
    public var bannerText: String?
    /// Set only when the server's and the installed client builds are both known and differ.
    public var versionWarning: VersionWarning?

    public init(status: ServerStatus?, hostname: String, checkedAt: Date?, now: Date, installedBuild: Int? = nil) {
        if case .mismatch(let server, let installed) = ClientVersion.compare(server: status?.serverClientBuild, installed: installedBuild) {
            let title = "Client version mismatch"
            let summary = "Server expects build \(server), you have \(installed)."
            let note = "Play still works; the game may not run."
            versionWarning = VersionWarning(title: title, summary: summary, note: note,
                                            accessibilityLabel: "Warning: client version mismatch. \(summary) \(note)")
        }
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        hostText = host.isEmpty ? "—" : host
        lastCheckedText = checkedAt.map { Self.relative(from: $0, to: now) } ?? "—"
        let banner = status?.banner?.trimmingCharacters(in: .whitespacesAndNewlines)
        bannerText = banner?.isEmpty == false ? banner : nil
        let reason = status?.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = ServerProbe.gamePort
        let latency = status?.latencyMs.map { "\($0) ms" } ?? "—"
        latencyText = latency
        if status?.state == .blocked {
            reasonText = "This URL isn't probed (https, or http to this Mac only). Play still works."
            reasonNote = nil
            reasonIsError = false
            lastCheckedText = "—"
        } else {
            reasonText = status?.state == .offline && reason?.isEmpty == false ? reason.map { $0.prefix(1).uppercased() + $0.dropFirst() } : nil
            reasonNote = reasonText == nil ? nil : "The server did not answer. Check the URL on the Edit tab, or Refresh."
            reasonIsError = true
        }

        switch status?.state {
        case .online:
            label = "Online"; symbol = .circle; tint = .online; portText = "\(port) · open"
            accessibilityLabel = status?.latencyMs.map { "Server online, \($0) milliseconds" } ?? "Server online"
        case .starting:
            label = "Starting"; symbol = .halfCircle; tint = .warning; portText = "unknown"
            accessibilityLabel = "Server starting"
        case .partial:
            label = "No game port"; symbol = .diamond; tint = .warning; portText = "\(port) · closed"
            accessibilityLabel = "Server reachable, game port closed"
        case .offline:
            label = "Offline"; symbol = .cross; tint = .offline; portText = "unknown"
            accessibilityLabel = reasonText.map { "Server offline, \($0.lowercased())" } ?? "Server offline"
        case .blocked:
            label = "Not checked"; symbol = .hollow; tint = .neutral; portText = "unknown"
            accessibilityLabel = "Server not checked, URL not probed"
        case .checking:
            label = "Checking…"; symbol = .hollow; tint = .neutral; portText = "…"
            accessibilityLabel = "Checking server"
        case nil:
            label = "Not checked"; symbol = .hollow; tint = .neutral; portText = "unknown"
            accessibilityLabel = "Server not checked"
        }
    }

    private static func relative(from then: Date, to now: Date) -> String {
        let s = Int(now.timeIntervalSince(then))
        if s < 10 { return "just now" }
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) h ago"
    }
}
