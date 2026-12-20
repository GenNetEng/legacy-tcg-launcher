import Foundation
import LauncherCore

/// Opener that blocks until `release()`, so a test can act while Play is awaiting the launch.
private final class HeldOpener: AppOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?
    private var released = false
    private var opening = false
    var isOpening: Bool { lock.withLock { opening } }

    func open(_ bundleURL: URL) async throws {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                opening = true
                if released { return true }
                cont = c; return false
            }
            if go { c.resume() }
        }
    }

    func release() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true; defer { cont = nil }; return cont
        }
        c?.resume()
    }
}

private struct NoopOpener: AppOpening { func open(_ bundleURL: URL) async throws {} }

private final class LaunchFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

func runLaunchStatusChecks() async {
    // #64 firstLaunchHint follows real state
    do {
        var c1 = sampleCfg; c1.hostname = "one.example"
        var c2 = sampleCfg; c2.hostname = "two.example"
        let p1 = Profile(name: "one", config: c1), p2 = Profile(name: "two", config: c2)
        let b = try BundleLocator.validate(makeFakeBundle())
        let g = GameLauncher(bundle: b, writer: CfgWriter(bundle: b, isGameRunning: { false }), opener: NoopOpener())
        let first = try await g.play(p1)
        check("hint: first launch shows the hint", first.firstLaunchHint)
        let again = try await g.play(p1)
        check("hint: relaunch of the same profile has no hint", !again.firstLaunchHint)
        let other = try await g.play(p2)
        check("hint: switching to another server shows the hint", other.firstLaunchHint)
    } catch { check("hint: setup", false, "\(error)") }

    // #61 Play must not overwrite "Game is running" set during the await
    do {
        let dir = tempDir()
        let made = try ProfileStore(directory: dir).create(name: "Srv", config: sampleCfg)
        let fixture = makeFixtureBundle("Launch61.app", build: "2.95.0.5815")
        let held = HeldOpener(), running = LaunchFlag()
        let m = await MainActor.run { () -> LauncherModel in
            let m = LauncherModel(directory: dir, opener: held, isGameRunning: { _ in running.value }, prober: FakeProber())
            m.load(); m.setBundleURL(fixture.root); m.select(made.id)
            return m
        }
        let task = Task { await m.play() }
        var waited = 0
        while !held.isOpening && waited < 200 { try? await Task.sleep(for: .milliseconds(10)); waited += 1 }
        running.value = true
        await MainActor.run { m.refreshRunning() }
        held.release()
        await task.value
        let status = await MainActor.run { m.status }
        check("play: launched does not overwrite Game is running", status == StatusMessages.gameRunning, "got \(status.text)")
    } catch { check("play: #61 setup", false, "\(error)") }

    // #65 game exits early: running then gone is never an error
    do {
        let dir = tempDir()
        let made = try ProfileStore(directory: dir).create(name: "Srv", config: sampleCfg)
        let fixture = makeFixtureBundle("Launch65.app", build: "2.95.0.5815")
        let running = LaunchFlag()
        let m = await MainActor.run { () -> LauncherModel in
            let m = LauncherModel(directory: dir, opener: NoopOpener(), isGameRunning: { _ in running.value }, prober: FakeProber())
            m.load(); m.setBundleURL(fixture.root); m.select(made.id)
            return m
        }
        await m.play()
        running.value = true
        await MainActor.run { m.refreshRunning() }
        running.value = false
        await MainActor.run { m.refreshRunning() }
        let status = await MainActor.run { m.status }
        check("play: game exiting early is not an error", status.kind != .error && status == StatusMessages.idle, "got \(status.text)")
    } catch { check("play: #65 setup", false, "\(error)") }
}
