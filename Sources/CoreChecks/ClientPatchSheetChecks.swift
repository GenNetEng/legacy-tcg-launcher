import Foundation
import LauncherCore

func runClientPatchSheetChecks() async {
    let t = FakeProbeTransport(routes: patchTestRoutes(patchTestZip(dll: "A-dll", exe: "A-exe")))
    guard let offer = try? await PatchFetcher(transport: t).offer(versionURL: "https://\(patchTestHost)/") else {
        check("sheet: fixture offer", false); return
    }
    let c = ConsentSheet(offer: offer)
    check("consent: title names the host", c.title == "Apply client patch from \(patchTestHost)?")
    check("consent: warns the patch is not from the game's publisher and runs with the user's permissions",
          c.intro.contains("not from the game's publisher") && c.intro.contains("your account's permissions") && c.intro.contains("restore the original files at any time"))
    check("consent: uses the term client patching", c.intro.hasPrefix("Client patching replaces"))
    let rows = Dictionary(uniqueKeysWithValues: c.rows.map { ($0.label, $0.value) })
    check("consent: server row", rows["Server"] == patchTestHost)
    check("consent: download URL is complete", rows["Download"] == "https://\(patchTestHost)/patch/5840/mac-repair.zip")
    check("consent: build row", rows["Build"] == "5840")
    check("consent: full 64-character SHA-256", rows["SHA-256"] == offer.patch.zipSHA256 && rows["SHA-256"]?.count == 64)
    check("consent: lists every replaced file by path",
          (rows["Replaces"] ?? "").split(separator: "\n").map(String.init).sorted() == offer.patch.files.map(\.path).sorted()
          && offer.patch.files.count == 2)
    check("consent: shared data sentence", c.footer == "Your decks and account data are not copied or separated: the patched and original game share them.")
    check("consent: Cancel is the default, Apply is not", c.cancelTitle == "Cancel" && c.confirmTitle == "Apply patch" && c.defaultAction == .cancel)
    check("consent: accessibility label names host, build and the choice",
          c.accessibilityLabel.contains(patchTestHost) && c.accessibilityLabel.contains("5840") && c.accessibilityLabel.contains("Cancel"))
    check("consent: never mentions reset client update", !(c.intro + c.footer).lowercased().contains("reset client update"))

    // a different offer gives different values (nothing hard-coded)
    let t2 = FakeProbeTransport(routes: patchTestRoutes(patchTestZip(dll: "B", exe: "B"), build: 5851))
    if let o2 = try? await PatchFetcher(transport: t2).offer(versionURL: "https://\(patchTestHost)/") {
        let c2 = ConsentSheet(offer: o2)
        check("consent: values follow the offer", c2.rows.first { $0.label == "Build" }?.value == "5851" && c2.rows.first { $0.label == "SHA-256" }?.value == o2.patch.zipSHA256 && o2.patch.zipSHA256 != offer.patch.zipSHA256)
    } else { check("consent: second offer", false) }

    let r = RestoreSheet(fileCount: 5)
    check("restore: title", r.title == "Restore the original game files?")
    check("restore: body counts the files and says what stops working",
          r.body.contains("The 5 patched files go back to the originals the launcher saved") && r.body.contains("will no longer work until you apply its patch again"))
    check("restore: Cancel is the default", r.cancelTitle == "Cancel" && r.confirmTitle == "Restore original" && r.defaultAction == .cancel)
    check("restore: no reset client update line", !r.body.lowercased().contains("reset client update") && !r.body.contains("Mods"))
    check("restore: singular file", RestoreSheet(fileCount: 1).body.contains("The 1 patched file goes back"))
    let unknown = RestoreSheet(fileCount: nil)
    check("restore: unknown count says no number", unknown.body.hasPrefix("The patched files go back to the originals the launcher saved")
          && !unknown.body.contains(where: { $0.isNumber }) && unknown.accessibilityLabel.contains("Restore original puts the files back"), unknown.body)
    check("restore: accessibility label", r.accessibilityLabel.contains("Restore the original game files?") && r.accessibilityLabel.contains("Cancel"))
}
