import Foundation
import LauncherCore

/// Plan item 1 (0.5.0, #46): a cfg without `hostname` imports with the versionURL's host.
private func draftOrNil(_ text: String) -> ImportDraft? { try? ProfileImport.draft(from: text, existingNames: []) }

private func hostError(_ name: String, _ text: String, _ expected: CakeConfigError) {
    do { _ = try ProfileImport.draft(from: text, existingNames: []); check(name, false, "no error thrown") }
    catch let e as CakeConfigError { check(name, e == expected, "got \(e)") }
    catch { check(name, false, "wrong error type \(error)") }
}

func runHostnameDefaultChecks() async {
    let two = "versionURL=https://game.example/path\nassetURL=https://assets.example/"
    let d = draftOrNil(two)
    check("hostname default: omitted hostname takes versionURL host", d?.config.hostname == "game.example", "\(String(describing: d?.config))")
    check("hostname default: flagged as defaulted", d?.hostnameDefaulted == true)
    check("hostname default: name falls back to the defaulted host", d?.name == "game.example", "\(String(describing: d?.name))")

    let explicit = draftOrNil("hostname=gateway.example\n" + two)
    check("hostname default: explicit hostname wins and is not flagged",
          explicit?.config.hostname == "gateway.example" && explicit?.hostnameDefaulted == false)

    check("hostname default: port is dropped",
          draftOrNil("versionURL=https://game.example:8443/v\nassetURL=https://a.example/")?.config.hostname == "game.example")
    check("hostname default: loopback http",
          draftOrNil("versionURL=http://127.0.0.1:8000/\nassetURL=http://127.0.0.1:8000/")?.config.hostname == "127.0.0.1")
    check("hostname default: IPv6 loopback is the bare address",
          draftOrNil("versionURL=http://[::1]:8000/\nassetURL=http://[::1]:8000/")?.config.hostname == "::1")
    check("hostname default: trailing newline and CRLF accepted",
          draftOrNil(two + "\r\n")?.config.hostname == "game.example")

    hostError("hostname default: missing versionURL keeps the missing-key error",
              "assetURL=https://a.example/", .missingKey("hostname"))
    hostError("hostname default: versionURL without a host keeps the missing-key error",
              "versionURL=not a url\nassetURL=https://a.example/", .missingKey("hostname"))
    hostError("hostname default: empty hostname stays an error",
              "hostname=\n" + two, .emptyValue("hostname"))
    // L2 (review): a percent-encoded control character in the host must not become the hostname.
    hostError("hostname default: encoded NUL in the host is refused",
              "versionURL=https://a%00b.example/\nassetURL=https://a.example/", .missingKey("hostname"))
    hostError("hostname default: encoded newline in the host is refused",
              "versionURL=https://a%0Ab.example/\nassetURL=https://a.example/", .missingKey("hostname"))
    hostError("hostname default: encoded tab in the host is refused",
              "versionURL=https://a%09b.example/\nassetURL=https://a.example/", .missingKey("hostname"))
    hostError("hostname default: missing assetURL still reported",
              "versionURL=https://game.example/", .missingKey("assetURL"))

    check("hostname default: normal 3-line import is not flagged",
          draftOrNil("hostname=h.example\nversionURL=https://h.example/\nassetURL=https://h.example/")?.hostnameDefaulted == false)
    check("hostname default: Play would write three lines with the defaulted host",
          d?.config.serialize() == "hostname=game.example\nversionURL=https://game.example/path\nassetURL=https://assets.example/",
          "\(String(describing: d?.config.serialize()))")

    // URL fetch returns the same draft; an error string never carries a value.
    let t = RecordingTransport(.body(status: 200, Data(two.utf8)))
    let r = await ProfileFetcher(transport: t).fetch(urlText: "https://game.example/cake.cfg", existingNames: [])
    if case .success(let fd) = r { check("hostname default: URL fetch defaults too", fd.config.hostname == "game.example" && fd.hostnameDefaulted) }
    else { check("hostname default: URL fetch defaults too", false, "\(r)") }
    let bad = RecordingTransport(.body(status: 200, Data("versionURL=secret-host-AAA\nassetURL=secret-host-BBB".utf8)))
    let br = await ProfileFetcher(transport: bad).fetch(urlText: "https://game.example/cake.cfg", existingNames: [])
    if case .failure(let e) = br { check("hostname default: fetch error carries no value", e == .invalidConfig(.missingKey("hostname")) && !e.message.contains("secret-host") && !String(describing: e).contains("secret-host")) }
    else { check("hostname default: fetch error carries no value", false, "\(br)") }
}
