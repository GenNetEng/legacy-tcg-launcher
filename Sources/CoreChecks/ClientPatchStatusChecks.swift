import Foundation
import LauncherCore

func runClientPatchStatusChecks() {
    let all: [ClientSwapError] = [.gameRunning, .verifyFailed, .missingVariant, .io, .originalsUnknown, .journalUnreadable, .busy]
    var texts = Set<String>()
    for e in all {
        let s = StatusMessages.launch(.clientSwapFailed(e))
        texts.insert(s.text)
        check("status swap: \(e) is an error or the running notice", s.kind == .error || e == .gameRunning)
        check("status swap: \(e) carries no path or file name", !s.text.contains("/") && !s.text.contains(".dll") && !s.text.contains("cake.cfg"), s.text)
    }
    check("status swap: each failure has its own text", texts.count == all.count, "\(texts.count)")
    check("status swap: running reuses the running notice", StatusMessages.launch(.clientSwapFailed(.gameRunning)) == StatusMessages.gameRunning)
    check("status swap: io keeps the PR 1 copy", StatusMessages.launch(.clientSwapFailed(.io)).text == "Couldn't switch the game client. Nothing was launched.")
    check("status swap: verifyFailed says nothing was changed", StatusMessages.launch(.clientSwapFailed(.verifyFailed)).text == "The client patch failed its safety check, so no game files were changed. Nothing was launched.")
    check("status swap: missingVariant says to apply the patch again", StatusMessages.launch(.clientSwapFailed(.missingVariant)).text.contains("Apply the server patch again"))
    for e in [ClientSwapError.originalsUnknown, .journalUnreadable] {
        check("status swap: \(e) tells the owner to reinstall", StatusMessages.launch(.clientSwapFailed(e)).text.contains("Reinstall the game"))
    }
    check("status swap: busy says another copy is working and nothing was launched", StatusMessages.launch(.clientSwapFailed(.busy)).text == "Another copy of the launcher is changing the game files. Nothing was launched. Try again in a moment.")
    check("status recovery: copy", StatusMessages.clientRecoveryFailed.text == "An interrupted game client change couldn't be undone. Reinstall the game to get its stock files back." && StatusMessages.clientRecoveryFailed.kind == .error)
}
