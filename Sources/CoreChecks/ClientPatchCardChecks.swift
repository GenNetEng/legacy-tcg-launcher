import Foundation
import LauncherCore

private let sha1 = String(repeating: "a", count: 64)
private let binding = ClientBinding(build: 5840, zipSHA256: sha1, serverHost: "assets.example")
private let marker = ClientMarker(build: 5840, zipSHA256: sha1)

private func card(_ cmp: ClientVersion.Comparison = .mismatch(server: 5840, installed: 5815), published: Bool = true,
                  binding: ClientBinding? = nil, marker: ClientMarker? = nil, staleness: PatchStaleness? = nil,
                  error: ClientSwapError? = nil, busy: Bool = false, restoring: Bool = false) -> ClientPatchCard {
    ClientPatchCard(comparison: cmp, patchPublished: published, binding: binding, marker: marker,
                    staleness: staleness, swapError: error, busy: busy, failedWhileRestoring: restoring)
}

func runClientPatchCardChecks() {
    // A: server ahead and a patch is published
    let a = card()
    check("card A: offer state", a.state == .offer)
    check("card A: title", a.title == "Client version mismatch")
    check("card A: summary names both builds", a.body == "Server expects build 5840, you have 5815.")
    check("card A: primary is Apply server patch…", a.primary == ClientPatchCard.Button(title: "Apply server patch…", id: .apply) && a.secondary == nil)
    check("card A: warning tint", a.tint == .warning)
    check("card A: note is the mockup copy", a.note == "This server publishes a client patch. Play still works, but the game may not run without it.")

    // no patch link, or server is not ahead: the existing card stays
    check("card: no patch published -> none", card(published: false).state == .none)
    check("card: server older than installed -> none", card(.mismatch(server: 5815, installed: 5840)).state == .none)
    check("card: versions match, no binding -> none", card(.match).state == .none)
    check("card: unknown versions, no binding -> none", card(.unknown).state == .none)

    // C: bound profile (works offline, comparison unknown)
    let c = card(.unknown, binding: binding, marker: marker)
    check("card C: installed state", c.state == .installed(build: 5840))
    check("card C: title carries build", c.title == "Client patch installed (build 5840)")
    check("card C: secondary-only Restore original", c.primary == nil && c.secondary == ClientPatchCard.Button(title: "Restore original", id: .restore))
    check("card C: ok tint", c.tint == .ok)
    check("card C: bound but not yet installed says ready", card(.unknown, binding: binding, marker: nil).title == "Client patch ready (build 5840)")
    check("card C: server current staleness stays C", card(.match, binding: binding, marker: marker, staleness: .current).state == .installed(build: 5840))
    check("card C: serverOlder stays C", card(binding: binding, marker: marker, staleness: .serverOlder(5815)).state == .installed(build: 5840))
    check("card C: unknown staleness stays C", card(binding: binding, marker: marker, staleness: .unknown).state == .installed(build: 5840))
    check("card C: bound profile beats offer", card(binding: binding, marker: marker).state == .installed(build: 5840))

    // D: server changed its patch
    let dNew = card(binding: binding, marker: marker, staleness: .newBuild(5851))
    check("card D: newBuild state", dNew.state == .changed(installedBuild: 5840, newBuild: 5851))
    check("card D: newBuild body names both builds", dNew.body.contains("5840") && dNew.body.contains("5851"))
    let dHash = card(binding: binding, marker: marker, staleness: .hashChanged)
    check("card D: hashChanged state", dHash.state == .changed(installedBuild: 5840, newBuild: nil))
    check("card D: hashChanged body says different files", dHash.body.contains("different files"))
    check("card D: buttons Review and Restore", dHash.primary == ClientPatchCard.Button(title: "Review new patch…", id: .review)
          && dHash.secondary == ClientPatchCard.Button(title: "Restore original", id: .restore))
    check("card D: never blocks Play", dHash.blocksPlay == false && dNew.blocksPlay == false && a.blocksPlay == false)
    check("card D: warning tint, reassurance note", dHash.tint == .warning && dHash.note.contains("Play is not blocked"))

    // E: each swap failure keeps its own copy
    let errors: [(ClientSwapError, String, Bool)] = [
        (.gameRunning, "The game is running. Quit it and try again.", true),
        (.verifyFailed, "The patch failed its safety check, so no game files were changed.", true),
        (.missingVariant, "This profile's client patch isn't saved on this Mac. Apply the server patch again.", true),
        (.io, "Couldn't change the game files (I/O error). The original files were restored.", true),
        (.originalsUnknown, "Original game files were not saved, so the patch can't be undone here. Reinstall the game to get them.", false),
        (.journalUnreadable, "An interrupted client change couldn't be undone. Reinstall the game to get the stock files back.", false),
        (.busy, "Another copy of the launcher is changing the game files. Try again in a moment.", true),
    ]
    for (err, text, retry) in errors {
        let e = card(error: err)
        check("card E: \(err) state", e.state == .failed(err))
        check("card E: \(err) body", e.body == text, e.body)
        check("card E: \(err) retry button \(retry ? "present" : "absent")", (e.primary?.id == .retry) == retry)
        check("card E: \(err) failure tint, title", e.tint == .failure && e.title == "Client patch could not be applied")
    }
    // every failure can be dismissed; a failed restore has its own title
    for (err, _, _) in errors { check("card E: \(err) has a Dismiss button", card(error: err).secondary == ClientPatchCard.Button(title: "Dismiss", id: .dismiss)) }
    let rf = card(error: .gameRunning, restoring: true)
    check("card E: failed restore title", rf.title == "Original files could not be restored" && rf.state == .failed(.gameRunning))
    check("card E: failed restore keeps a retry button", rf.primary?.id == .retry)
    check("card E: beats offer and installed", card(binding: binding, marker: marker, error: .io).state == .failed(.io))

    // busy
    let b = card(busy: true)
    check("card busy: title Applying…", b.title == "Applying…" && b.state == .busy)
    check("card busy: buttons disabled and absent", b.buttonsDisabled && b.primary == nil && b.secondary == nil)
    check("card busy: wins over error", card(error: .io, busy: true).state == .busy)

    // accessibility and copy rules across every state
    let all: [(String, ClientPatchCard)] = [("A", a), ("C", c), ("D", dHash), ("E", card(error: .io)), ("busy", b)]
    for (name, c) in all {
        check("card \(name): accessibility label non-empty and states the status",
              !c.accessibilityLabel.isEmpty && ["Warning", "OK", "Failure", "Working"].contains { c.accessibilityLabel.hasPrefix($0) }, c.accessibilityLabel)
        check("card \(name): never mentions reset client update", !(c.title + c.body + c.note).lowercased().contains("reset client update"))
        check("card \(name): symbol present (status not by colour alone)", c.symbol != .none)
    }
}
