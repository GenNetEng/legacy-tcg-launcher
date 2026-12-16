import AppKit
import Foundation

/// Opens an app bundle. Production: `NSWorkspaceOpener`. Tests inject a fake.
public protocol AppOpening: Sendable {
    func open(_ bundleURL: URL) async throws
}

/// Launches via `NSWorkspace` (direct exec from an agent shell exited within seconds).
public struct NSWorkspaceOpener: AppOpening {
    public init() {}

    public func open(_ bundleURL: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = false
        _ = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
    }
}

public enum LaunchError: Error, Equatable, Sendable {
    /// The cfg write failed (includes the game already running). Nothing was launched.
    case applyFailed(CfgWriterError)
    /// The cfg was written but the launch failed. The cfg is not rolled back.
    case launchFailed(String)
    /// Profile config invalid (CR/LF or empty field). Nothing was written or launched.
    case invalidProfile(CakeConfigError)
}

public struct LaunchResult: Equatable, Sendable {
    /// The first launch after a server switch re-downloads client data; UI shows a hint.
    public let firstLaunchHint: Bool
}

/// Writes the profile's cfg, then launches the bundle.
public struct GameLauncher: Sendable {
    public let bundle: GameBundle
    private let writer: CfgWriter
    private let opener: AppOpening

    public init(bundle: GameBundle, writer: CfgWriter? = nil, opener: AppOpening = NSWorkspaceOpener()) {
        self.bundle = bundle
        self.writer = writer ?? CfgWriter(bundle: bundle)
        self.opener = opener
    }

    public func play(_ profile: Profile) async throws -> LaunchResult {
        do { try writer.apply(profile) }
        catch let e as CfgWriterError { throw LaunchError.applyFailed(e) }
        catch let e as CakeConfigError { throw LaunchError.invalidProfile(e) }
        catch { throw LaunchError.applyFailed(.io) }
        do { try await opener.open(bundle.root) }
        catch {
            let ns = error as NSError
            throw LaunchError.launchFailed("\(ns.domain) \(ns.code): \(ns.localizedDescription)")
        }
        return LaunchResult(firstLaunchHint: true)
    }
}
