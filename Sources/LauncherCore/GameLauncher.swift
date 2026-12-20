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
    /// Switching the game client's files failed (and was rolled back). Nothing was launched.
    case clientSwapFailed(ClientSwapError)
}

/// Something worth telling the owner after Play went ahead without the client change they expected.
public enum ClientPrepareNote: Equatable, Sendable {
    /// The profile's approved patch is not in the store; the game launched with whatever client files it has.
    case missingVariant
    /// The bundle holds a patched client and the stock files were never captured.
    case originalsUnknown
}

/// Puts the right client files in the bundle for a profile before the cfg is written.
public protocol ClientSwapping: Sendable {
    func prepare(for profile: Profile) throws -> ClientPrepareNote?
}

public struct LaunchResult: Equatable, Sendable {
    /// True when this launch switched the cfg to a different server (the game re-downloads data); UI shows a hint.
    public let firstLaunchHint: Bool
    public let clientNote: ClientPrepareNote?

    public init(firstLaunchHint: Bool, clientNote: ClientPrepareNote? = nil) {
        self.firstLaunchHint = firstLaunchHint
        self.clientNote = clientNote
    }
}

/// Writes the profile's cfg, then launches the bundle.
public struct GameLauncher: Sendable {
    public let bundle: GameBundle
    private let writer: CfgWriter
    private let opener: AppOpening
    private let client: ClientSwapping?

    public init(bundle: GameBundle, writer: CfgWriter? = nil, opener: AppOpening = NSWorkspaceOpener(), client: ClientSwapping? = nil) {
        self.bundle = bundle
        self.writer = writer ?? CfgWriter(bundle: bundle)
        self.opener = opener
        self.client = client
    }

    public func play(_ profile: Profile) async throws -> LaunchResult {
        var note: ClientPrepareNote?
        if let client {
            do { try profile.config.validate() }
            catch let e as CakeConfigError { throw LaunchError.invalidProfile(e) }
            catch { throw LaunchError.applyFailed(.io) }
            do { note = try client.prepare(for: profile) }
            catch ClientSwapError.gameRunning { throw LaunchError.applyFailed(.gameRunning) }
            catch let e as ClientSwapError { throw LaunchError.clientSwapFailed(e) }
            catch { throw LaunchError.clientSwapFailed(.io) }
        }
        // The game re-downloads data only when the server changes; the cfg on disk is the last applied one.
        let previous = try? String(contentsOf: bundle.cfgURL, encoding: .utf8)
        let serverChanged = previous != profile.config.serialize()
        do { try writer.apply(profile) }
        catch let e as CfgWriterError { throw LaunchError.applyFailed(e) }
        catch let e as CakeConfigError { throw LaunchError.invalidProfile(e) }
        catch { throw LaunchError.applyFailed(.io) }
        do { try await opener.open(bundle.root) }
        catch {
            let ns = error as NSError
            throw LaunchError.launchFailed("\(ns.domain) \(ns.code): \(ns.localizedDescription)")
        }
        return LaunchResult(firstLaunchHint: serverChanged, clientNote: note)
    }
}
