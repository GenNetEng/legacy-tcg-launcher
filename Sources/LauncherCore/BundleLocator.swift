import AppKit
import Foundation

public enum BundleError: Error, Equatable, Sendable {
    case notFound
    case notADirectory
    case missingConfig
    /// `cake.cfg` is a symlink or not a regular file (refuse to write through it).
    case configNotRegularFile
    case missingExecutable
}

/// A validated PTCGO app bundle.
public struct GameBundle: Equatable, Sendable {
    public let root: URL
    public var cfgURL: URL { root.appendingPathComponent("Contents/Resources/cake.cfg") }
    public var macOSDir: URL { root.appendingPathComponent("Contents/MacOS") }
}

public enum BundleLocator {
    public static let defaultURL = URL(fileURLWithPath: "/Applications/Pokemon Trading Card Game Online.app")

    /// Accepts a bundle that has `Contents/Resources/cake.cfg` (regular file)
    /// and at least one entry in `Contents/MacOS`.
    public static func validate(_ url: URL) throws -> GameBundle {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw BundleError.notFound }
        // A symlinked bundle path is fine (e.g. /Applications aliases): resolve it.
        let root = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) else { throw BundleError.notFound }
        guard isDir.boolValue else { throw BundleError.notADirectory }
        let bundle = GameBundle(root: root)
        var cfg = stat()
        guard lstat(bundle.cfgURL.path, &cfg) == 0 else { throw BundleError.missingConfig }
        guard (cfg.st_mode & S_IFMT) == S_IFREG else { throw BundleError.configNotRegularFile }
        let execs = (try? FileManager.default.contentsOfDirectory(atPath: bundle.macOSDir.path)) ?? []
        guard !execs.isEmpty else { throw BundleError.missingExecutable }
        return bundle
    }

    /// True when a running app was launched from this bundle.
    public static func isRunning(_ bundle: GameBundle) -> Bool {
        let target = bundle.root.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target
        }
    }
}
