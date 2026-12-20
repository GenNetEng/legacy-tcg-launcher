import Foundation
import LauncherCore

/// Transport whose GETs never answer until cancelled (a server that accepts and then stalls).
private final class HangingTransport: ProbeTransport, @unchecked Sendable {
    func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        try await Task.sleep(for: .seconds(3600)); throw URLError(.timedOut)
    }
    func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool { false }
}

let patchTestHost = "assets.example.org"
let patchTestApp = "Pokemon Trading Card Game Online.app/Contents/"
private let app = patchTestApp

func patchTestZip(dll: String, exe: String) -> Data {
    let m2h = "N\(app)Resources/Data/Managed/core.dll\nN\(app)MacOS/x\n"
    return makeStoredZip([("PATCHDATA.M2H", Data(m2h.utf8), nil),
                          (app + "Resources/Data/Managed/core.dll", Data(dll.utf8), nil),
                          (app + "MacOS/x", Data(exe.utf8), nil)])
}

/// A patch that lists a file the bundle does not have, so install fails before it writes anything.
func patchTestZipWithMissingFile() -> Data {
    let m2h = "N\(patchTestApp)MacOS/x\nN\(patchTestApp)Resources/Data/Managed/absent.dll\n"
    return makeStoredZip([("PATCHDATA.M2H", Data(m2h.utf8), nil), (patchTestApp + "MacOS/x", Data("C-exe".utf8), nil),
                          (patchTestApp + "Resources/Data/Managed/absent.dll", Data("C".utf8), nil)])
}

func patchTestRoutes(_ z: Data, build: Int = 5840) -> [String: FakeProbeTransport.Route] {
    ["/patch/manifest.json": .reply(status: 200, body: #"{"LatestMacClientVersion":\#(build),"MacClientDownloadLink":"https://\#(patchTestHost)/patch/5840/mac-repair.zip"}"#),
     "/patch/5840/mac-repair.zip": .rawReply(status: 200, body: z)]
}

private struct Rig {
    let model: LauncherModel
    let bundle: GameBundle
    let dir: URL
    let profile: Profile
    let transport: ProbeTransport
}

@MainActor private func rig(_ transport: ProbeTransport, running: @escaping @Sendable () -> Bool = { false },
                            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                            dropDLL: Bool = false) -> Rig? {
    let dir = tempDir()
    let ps = ProfileStore(directory: dir)
    guard let p = try? ps.create(name: "Srv", config: CakeConfig(hostname: patchTestHost, versionURL: "https://\(patchTestHost)/", assetURL: "https://\(patchTestHost)/")) else { return nil }
    let bundle = makeFixtureBundle("PM-\(UUID().uuidString.prefix(6)).app", build: "2.95.0.5815")
    if dropDLL { try? FileManager.default.removeItem(at: bundle.root.appendingPathComponent("Contents/Resources/Data/Managed/core.dll")) }
    let m = LauncherModel(directory: dir, opener: FakeOpener(cfgURL: bundle.cfgURL), isGameRunning: { _ in running() },
                          prober: FakeProber(), listingTransport: transport, sleep: sleep)
    m.load(); m.setBundleURL(bundle.root); m.select(p.id)
    return Rig(model: m, bundle: bundle, dir: dir, profile: p, transport: transport)
}

private func file(_ b: GameBundle, _ rel: String) -> Data? { try? Data(contentsOf: b.root.appendingPathComponent("Contents/" + rel)) }
private func storeEmpty(_ dir: URL) -> Bool { ClientVariantStore(directory: dir.appendingPathComponent("clients")).allRecords().isEmpty }

func runClientPatchModelChecks() async {
    let zipA = patchTestZip(dll: "A-dll", exe: "A-exe")
    let tA = FakeProbeTransport(routes: patchTestRoutes(zipA))

    // ServerStatus carries "patch published" (cheap: manifest only)
    check("manifest link: https link published", ClientVersion.patchLinkPublished(inManifest: Data(#"{"LatestMacClientVersion":5840,"MacClientDownloadLink":"https://a.example/p.zip"}"#.utf8)))
    for (name, body) in [("missing", #"{"LatestMacClientVersion":5840}"#), ("http", #"{"MacClientDownloadLink":"http://a.example/p.zip"}"#),
                         ("empty", #"{"MacClientDownloadLink":""}"#), ("number", #"{"MacClientDownloadLink":5}"#), ("garbage", "<html>")] {
        check("manifest link: \(name) -> not published", !ClientVersion.patchLinkPublished(inManifest: Data(body.utf8)))
    }
    do {
        let t = FakeProbeTransport(routes: ["/health": .reply(status: 200, body: #"{"status":"ok","ready":true}"#),
                                            "/patch/manifest.json": .reply(status: 200, body: #"{"LatestMacClientVersion":5840,"MacClientDownloadLink":"https://\#(patchTestHost)/p.zip"}"#)])
        let s = await ServerProbe(transport: t).probe(versionURL: "https://\(patchTestHost)/", hostname: patchTestHost)
        check("probe: status reports patch published", s.patchPublished && s.serverClientBuild == 5840)
        let t2 = FakeProbeTransport(routes: ["/health": .reply(status: 200, body: #"{"status":"ok","ready":true}"#),
                                             "/patch/manifest.json": .reply(status: 200, body: #"{"LatestMacClientVersion":5840}"#)])
        let s2 = await ServerProbe(transport: t2).probe(versionURL: "https://\(patchTestHost)/", hostname: patchTestHost)
        check("probe: no link means not published", !s2.patchPublished)
    }

    // requesting an offer has no side effects; cancel leaves nothing behind
    if let r = await MainActor.run(body: { rig(tA) }) {
        await r.model.requestPatchOffer()
        let offer = await MainActor.run { r.model.pendingOffer }
        check("model: offer fetched", offer?.build == 5840)
        let binding = await MainActor.run { r.model.selectedProfile?.clientBinding }
        check("model: requesting an offer stores nothing and binds nothing", binding == nil && storeEmpty(r.dir) && file(r.bundle, "MacOS/x") == Data("stock-exe".utf8))
        await MainActor.run { r.model.cancelPatch() }
        let after = await MainActor.run { (r.model.pendingOffer, r.model.selectedProfile?.clientBinding) }
        check("model: cancel clears the offer, store and profile unchanged", after.0 == nil && after.1 == nil && storeEmpty(r.dir) && ClientMarker.read(r.bundle) == nil)
    } else { check("model: rig", false) }

    // confirm: approve once, install, card becomes installed
    if let r = await MainActor.run(body: { rig(tA) }) {
        await r.model.requestPatchOffer()
        await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.selectedProfile?.clientBinding, r.model.pendingOffer, r.model.patchError, r.model.isPatching, r.model.installedBuild, r.model.patchCard.state) }
        check("model: confirm binds the profile", s.0?.build == 5840 && s.0?.zipSHA256 == ClientMarker.read(r.bundle)?.zipSHA256)
        check("model: confirm installs the patch files and marker", file(r.bundle, "MacOS/x") == Data("A-exe".utf8) && file(r.bundle, "Resources/Data/Managed/core.dll") == Data("A-dll".utf8) && ClientMarker.read(r.bundle)?.build == 5840)
        check("model: confirm clears the offer, no error, not busy", s.1 == nil && s.2 == nil && !s.3)
        check("model: installed build reads the marker", s.4 == 5840)
        check("model: card is installed", s.5 == .installed(build: 5840), "\(s.5)")
        let fileCount = await MainActor.run { r.model.restoreFileCount }
        check("model: restore sheet counts the installed patch's files", fileCount == 2, "\(fileCount)")
        check("model: store holds exactly one variant", ClientVariantStore(directory: r.dir.appendingPathComponent("clients")).allRecords().count == 1)
        // restore
        await r.model.restoreOriginalClient()
        let t = await MainActor.run { (r.model.selectedProfile?.clientBinding, r.model.patchError, r.model.installedBuild) }
        check("model: restore puts stock files back byte for byte", file(r.bundle, "MacOS/x") == Data("stock-exe".utf8) && file(r.bundle, "Resources/Data/Managed/core.dll") == Data("stock-dll".utf8))
        check("model: restore removes the marker and clears the binding", ClientMarker.read(r.bundle) == nil && t.0 == nil && t.1 == nil && t.2 == 5815)
        let persisted = (try? ProfileStore(directory: r.dir).get(r.profile.id))?.clientBinding
        check("model: cleared binding is persisted", persisted == nil)
    } else { check("model: rig confirm", false) }

    // game running: both actions refuse, nothing written
    do {
        let flag = Flag()
        if let r = await MainActor.run(body: { rig(tA, running: { flag.value }) }) {
            await r.model.requestPatchOffer()
            flag.value = true
            await r.model.confirmPatch()
            let c = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding, r.model.pendingOffer) }
            check("model: confirm refuses while the game runs", c.0 == .gameRunning && c.1 == nil && c.2 != nil && storeEmpty(r.dir) && file(r.bundle, "MacOS/x") == Data("stock-exe".utf8))
            flag.value = false
            await r.model.confirmPatch()
            let ok = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding?.build) }
            check("model: retry after quitting the game succeeds", ok.0 == nil && ok.1 == 5840 && ClientMarker.read(r.bundle)?.build == 5840)
            flag.value = true
            await r.model.restoreOriginalClient()
            let rr = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding) }
            check("model: restore refuses while the game runs", rr.0 == .gameRunning && rr.1 != nil && file(r.bundle, "MacOS/x") == Data("A-exe".utf8))
        } else { check("model: rig running", false) }
    }

    // swap failure: rolled back, nothing bound, Play still launches
    if let r = await MainActor.run(body: { rig(tA, dropDLL: true) }) {
        await r.model.requestPatchOffer()
        await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding, r.model.isPatching, r.model.patchCard.state) }
        check("model: failed swap sets an error and is not busy", s.0 != nil && !s.2)
        check("model: failed swap binds nothing and leaves the stock files", s.1 == nil && file(r.bundle, "MacOS/x") == Data("stock-exe".utf8) && ClientMarker.read(r.bundle) == nil)
        check("model: failed swap shows the failure card", { if case .failed = s.3 { return true } else { return false } }())
        await r.model.play()
        let st = await MainActor.run { r.model.status }
        check("model: Play still launches after a failed patch", st.text.hasPrefix("Launched Srv"), st.text)
    } else { check("model: rig drop", false) }

    // #145: the staleness download is capped near the approved zip's size
    do {
        let t = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(t) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            await r.model.checkPatchStaleness(force: true)
            let cap = t.requestedMaxBytes["/patch/5840/mac-repair.zip"]
            let want = zipA.count + (1 << 20) + 1
            check("model: staleness asks the transport for at most the stored size plus 1 MiB", cap == want, "cap \(String(describing: cap)) want \(want)")
            let cur = await MainActor.run { r.model.patchStaleness }
            check("model: unchanged zip under the cap is current", cur == .current, "\(String(describing: cur))")
        } else { check("model: rig cap", false) }
        // a server answering with a much bigger zip: changed, not an error, Play not blocked
        let big = patchTestZip(dll: String(repeating: "D", count: 2 << 20), exe: "A-exe")
        let t2 = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(t2) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            t2.setRoutes(patchTestRoutes(big))
            await r.model.checkPatchStaleness(force: true)
            let h = await MainActor.run { (r.model.patchStaleness, r.model.patchCard.state) }
            check("model: a zip far past the stored size reads as changed", h.0 == .hashChanged && h.1 == .changed(installedBuild: 5840, newBuild: nil), "\(h)")
            await r.model.play()
            let st = await MainActor.run { r.model.status }
            check("model: Play is not blocked by an oversize staleness answer", st.text.hasPrefix("Launched Srv"), st.text)
        } else { check("model: rig cap big", false) }
        // Apply keeps its 50 MiB cap: a patch bigger than the staleness slack still applies
        let t3 = FakeProbeTransport(routes: patchTestRoutes(big))
        if let r = await MainActor.run(body: { rig(t3) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding?.build) }
            check("model: Apply still takes a patch bigger than the staleness slack", s.0 == nil && s.1 == 5840 && ClientMarker.read(r.bundle)?.build == 5840, "\(String(describing: s.0))")
            check("model: Apply asked for the 50 MiB cap", t3.requestedMaxBytes["/patch/5840/mac-repair.zip"] == (50 << 20) + 1)
        } else { check("model: rig cap apply", false) }
    }

    // #148: no invented file count when the stored record is missing
    if let r = await MainActor.run(body: { rig(tA) }) {
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        let known = await MainActor.run { r.model.restoreFileCount }
        check("model: restore count is the stored patch's file count", known == 2, "\(String(describing: known))")
        let sha = await MainActor.run { r.model.selectedProfile?.clientBinding?.zipSHA256 ?? "x" }
        try? FileManager.default.removeItem(at: r.dir.appendingPathComponent("clients/\(sha)"))
        let unknown = await MainActor.run { r.model.restoreFileCount }
        check("model: restore count is nil when the record is missing", unknown == nil, "\(String(describing: unknown))")
    } else { check("model: rig restore count", false) }

    // #146: a mid-swap fault injected through the model seam
    do {
        let t = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(t) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let before = await MainActor.run { r.model.selectedProfile?.clientBinding }
            await MainActor.run { r.model.swapperHook = { $0.faultAfterRenames = 1 } }
            t.setRoutes(patchTestRoutes(patchTestZip(dll: "B-dll", exe: "B-exe"), build: 5851))
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding, r.model.isPatching) }
            check("model: mid-swap fault sets an error, keeps the previous binding", s.0 == .io && s.1 == before && before != nil && !s.2, "\(String(describing: s.0)) \(String(describing: s.1))")
            check("model: mid-swap fault rolls the bundle back to the installed patch", file(r.bundle, "MacOS/x") == Data("A-exe".utf8) && file(r.bundle, "Resources/Data/Managed/core.dll") == Data("A-dll".utf8) && ClientMarker.read(r.bundle)?.build == 5840)
            check("model: mid-swap fault leaves no orphan variant", ClientVariantStore(directory: r.dir.appendingPathComponent("clients")).allRecords().count == 1)
        } else { check("model: rig fault seeded", false) }
    }
    if let r = await MainActor.run(body: { rig(tA) }) {
        await MainActor.run { r.model.swapperHook = { $0.faultAfterRenames = 1 } }
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding, r.model.isPatching) }
        check("model: mid-swap fault on a first Apply binds nothing", s.0 == .io && s.1 == nil && !s.2, "\(String(describing: s.0)) \(String(describing: s.1))")
        check("model: mid-swap fault rolls the bundle back to stock", file(r.bundle, "MacOS/x") == Data("stock-exe".utf8) && file(r.bundle, "Resources/Data/Managed/core.dll") == Data("stock-dll".utf8) && ClientMarker.read(r.bundle) == nil)
        check("model: mid-swap fault leaves no orphan variant and no leftovers", storeEmpty(r.dir)
              && ((try? FileManager.default.contentsOfDirectory(atPath: r.bundle.root.appendingPathComponent("Contents").path)) ?? []).filter { $0.hasPrefix(".sparklab") }.isEmpty)
    } else { check("model: rig fault", false) }

    // #147: tooLarge and hash failures at offer time
    do {
        var corrupt = patchTestZip(dll: "A-dll", exe: "A-exe")
        if let r = corrupt.range(of: Data("A-dll".utf8)) { corrupt.replaceSubrange(r, with: Data("X-dll".utf8)) }
        for (name, z, text) in [("too large", Data(count: (50 << 20) + 1), "the file is too large"),
                                ("bad checksum", corrupt, "the file failed verification")] {
            if let r = await MainActor.run(body: { rig(FakeProbeTransport(routes: patchTestRoutes(z))) }) {
                await r.model.requestPatchOffer()
                let s = await MainActor.run { (r.model.pendingOffer, r.model.status, r.model.selectedProfile?.clientBinding) }
                check("model: offer failure (\(name)) says why and stores nothing", s.0 == nil && s.2 == nil && storeEmpty(r.dir) && s.1.kind == .error && s.1.text.contains(text), s.1.text)
            } else { check("model: rig offer \(name)", false) }
        }
    }

    // #149: a failed Apply does not leave an orphan variant
    if let r = await MainActor.run(body: { rig(tA, dropDLL: true) }) {
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding) }
        check("model: failed Apply removes the variant it just stored", s.0 != nil && s.1 == nil && storeEmpty(r.dir), "\(ClientVariantStore(directory: r.dir.appendingPathComponent("clients")).allRecords().count) stored")
    } else { check("model: rig orphan", false) }
    if let r = await MainActor.run(body: { rig(tA) }) {
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        await r.model.restoreOriginalClient() // binding cleared, variant stays in the store
        try? FileManager.default.removeItem(at: r.bundle.root.appendingPathComponent("Contents/Resources/Data/Managed/core.dll"))
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding) }
        check("model: failed Apply keeps a variant that was stored before", s.0 != nil && s.1 == nil && ClientVariantStore(directory: r.dir.appendingPathComponent("clients")).allRecords().count == 1)
    } else { check("model: rig orphan kept", false) }
    if let r = await MainActor.run(body: { rig(tA, dropDLL: true) }) {
        await r.model.requestPatchOffer()
        let offerSHA = await MainActor.run { r.model.pendingOffer?.patch.zipSHA256 ?? "" }
        let ps = ProfileStore(directory: r.dir)
        if var other = try? ps.create(name: "Other", config: CakeConfig(hostname: patchTestHost, versionURL: "https://\(patchTestHost)/", assetURL: "https://\(patchTestHost)/")) {
            other.clientBinding = ClientBinding(build: 5840, zipSHA256: offerSHA, serverHost: "https://\(patchTestHost)")
            try? ps.update(other)
        }
        await MainActor.run { r.model.load(); r.model.select(r.profile.id) }
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding) }
        check("model: failed Apply keeps a variant another profile is bound to", s.0 != nil && s.1 == nil && ClientVariantStore(directory: r.dir.appendingPathComponent("clients")).allRecords().count == 1, "\(String(describing: s.0))")
    } else { check("model: rig orphan bound", false) }

    // offer fetch failures: error status, no state change
    for (name, rt) in [("network", [String: FakeProbeTransport.Route]()),
                       ("no link", ["/patch/manifest.json": .reply(status: 200, body: #"{"LatestMacClientVersion":5840}"#)]),
                       ("bad zip", patchTestRoutes(Data("not a zip".utf8)))] {
        if let r = await MainActor.run(body: { rig(FakeProbeTransport(routes: rt)) }) {
            await r.model.requestPatchOffer()
            let s = await MainActor.run { (r.model.pendingOffer, r.model.status, r.model.selectedProfile?.clientBinding, r.model.isPatching) }
            check("model: offer failure (\(name)) leaves no offer, binding or store", s.0 == nil && s.2 == nil && storeEmpty(r.dir) && !s.3)
            check("model: offer failure (\(name)) reports an error status", s.1.kind == .error && s.1.text.hasPrefix("Couldn't get the server's client patch"), s.1.text)
        } else { check("model: rig offer failure", false) }
    }

    // confirm without an offer does nothing
    if let r = await MainActor.run(body: { rig(tA) }) {
        await r.model.confirmPatch()
        let s = await MainActor.run { (r.model.selectedProfile?.clientBinding, r.model.patchError) }
        check("model: confirm with no offer is a no-op", s.0 == nil && s.1 == nil && storeEmpty(r.dir))
    }

    // staleness: only for bound profiles, never blocks Play
    let tS = FakeProbeTransport(routes: patchTestRoutes(zipA))
    if let r = await MainActor.run(body: { rig(tS) }) {
        await r.model.checkPatchStaleness(force: true)
        check("model: unbound profile makes no staleness request", tS.requested.isEmpty)
        await r.model.requestPatchOffer(); await r.model.confirmPatch()
        await r.model.checkPatchStaleness(force: true)
        let cur = await MainActor.run { r.model.patchStaleness }
        check("model: unchanged patch is current", cur == .current, "\(String(describing: cur))")
    }
    do {
        let t = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(t) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            t.setRoutes(patchTestRoutes(patchTestZip(dll: "B-dll", exe: "B-exe")))
            await r.model.checkPatchStaleness(force: true)
            let h = await MainActor.run { (r.model.patchStaleness, r.model.patchCard.state) }
            check("model: changed zip is hashChanged and shows card D", h.0 == .hashChanged && h.1 == .changed(installedBuild: 5840, newBuild: nil), "\(h)")
            t.setRoutes(patchTestRoutes(patchTestZip(dll: "B-dll", exe: "B-exe"), build: 5851))
            await r.model.checkPatchStaleness(force: true)
            let n = await MainActor.run { r.model.patchStaleness }
            check("model: newer build is newBuild", n == .newBuild(5851), "\(String(describing: n))")
            await r.model.play()
            let st = await MainActor.run { r.model.status }
            check("model: Play is not blocked by a stale patch", st.text.hasPrefix("Launched Srv"), st.text)
            check("model: Play keeps the approved variant", file(r.bundle, "MacOS/x") == Data("A-exe".utf8))
        }
    }
    do { // a stalled server never delays the caller beyond the cap
        let rec = SleepRecorder()
        if let r = await MainActor.run(body: { rig(tA, sleep: { rec.record($0) }) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let hung = await MainActor.run { () -> LauncherModel in
                let m = LauncherModel(directory: r.dir, opener: FakeOpener(cfgURL: r.bundle.cfgURL), isGameRunning: { _ in false },
                                      prober: FakeProber(), listingTransport: HangingTransport(), sleep: { rec.record($0) })
                m.load(); m.setBundleURL(r.bundle.root); m.select(r.profile.id)
                return m
            }
            let started = Date()
            await hung.checkPatchStaleness(force: true)
            let s = await MainActor.run { hung.patchStaleness }
            check("model: stalled staleness check returns at the cap with no result", s == nil && Date().timeIntervalSince(started) < 5, "\(String(describing: s))")
            check("model: staleness cap is 5 seconds", rec.durations == [.seconds(5)], "\(rec.durations)")
        }
    }

    // review fixes: a failed Review keeps the working patch; selection clears stale offer and error; staleness once per session
    do {
        let missing = patchTestZipWithMissingFile()
        let t = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(t) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let before = await MainActor.run { r.model.selectedProfile?.clientBinding }
            t.setRoutes(patchTestRoutes(missing, build: 5851))
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            let s = await MainActor.run { (r.model.selectedProfile?.clientBinding, r.model.patchError, r.model.pendingOffer) }
            check("model: a failed Review keeps the previous binding", s.0 == before && before != nil && s.1 != nil, "\(String(describing: s.0))")
            check("model: a failed Review leaves the installed patch in place", file(r.bundle, "MacOS/x") == Data("A-exe".utf8) && ClientMarker.read(r.bundle)?.build == 5840)
            check("model: the offer is consumed once Apply is chosen", s.2 == nil)
            check("model: persisted binding is also unchanged", (try? ProfileStore(directory: r.dir).get(r.profile.id))?.clientBinding == before)
            await r.model.retryPatch()
            let p = await MainActor.run { r.model.pendingOffer }
            check("model: Try again fetches a fresh offer for consent, never reuses the old one", p?.build == 5851 && ClientMarker.read(r.bundle)?.build == 5840)
        } else { check("model: rig review", false) }
    }
    do {
        let flag = Flag()
        if let r = await MainActor.run(body: { rig(tA, running: { flag.value }) }) {
            await r.model.requestPatchOffer()
            flag.value = true
            await r.model.confirmPatch()   // refused: error set, offer kept
            await MainActor.run { r.model.select(nil) }
            let s = await MainActor.run { (r.model.pendingOffer, r.model.patchError) }
            check("model: selecting another profile clears the pending offer and the error", s.0 == nil && s.1 == nil)
            flag.value = true
            await r.model.restoreOriginalClient()
            let e = await MainActor.run { r.model.patchCard }
            check("model: no profile, no card error", e.state == .none)
        }
        if let r = await MainActor.run(body: { rig(tA, running: { flag.value }) }) {
            flag.value = false
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            flag.value = true
            await r.model.restoreOriginalClient()
            let c = await MainActor.run { r.model.patchCard }
            check("model: a refused restore shows the restore failure title", c.title == "Original files could not be restored", c.title)
            flag.value = false
            await r.model.retryPatch()
            let t = await MainActor.run { (r.model.patchError, r.model.selectedProfile?.clientBinding) }
            check("model: Try again after a failed restore restores", t.0 == nil && t.1 == nil && ClientMarker.read(r.bundle) == nil)
            await MainActor.run { r.model.dismissPatchError() }
        }
    }
    do {
        let tS = FakeProbeTransport(routes: patchTestRoutes(zipA))
        if let r = await MainActor.run(body: { rig(tS) }) {
            await r.model.requestPatchOffer(); await r.model.confirmPatch()
            tS.clearRequests()
            await r.model.checkPatchStaleness()
            let first = tS.requested.count
            await r.model.checkPatchStaleness()
            check("model: staleness is fetched once per profile per session", first > 0 && tS.requested.count == first, "\(first) \(tS.requested.count)")
            await r.model.checkPatchStaleness(force: true)
            check("model: force re-checks", tS.requested.count > first)
        }
    }
    do { // Play and a patch change cannot overlap
        if let r = await MainActor.run(body: { rig(tA) }) {
            async let a: Void = r.model.requestPatchOffer()
            await a
            await r.model.confirmPatch()
            await r.model.play()
            let st = await MainActor.run { r.model.status }
            check("model: Play after patching launches the patched client", st.text.hasPrefix("Launched Srv") && file(r.bundle, "MacOS/x") == Data("A-exe".utf8), st.text)
        }
    }
}

final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock(); private var d: [Duration] = []
    var durations: [Duration] { lock.withLock { d } }
    func record(_ x: Duration) { lock.withLock { d.append(x) } }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}
