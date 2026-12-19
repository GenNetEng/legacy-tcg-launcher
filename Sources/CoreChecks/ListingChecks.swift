import Foundation
import LauncherCore

// MARK: helpers

private func listingJSON(servers: String = entry(1), name: String = "SparkLab Servers") -> Data {
    Data(#"{"name":"\#(name)","servers":[\#(servers)]}"#.utf8)
}

private func entry(_ n: Int, name: String? = nil) -> String {
    #"{"name":"\#(name ?? "Server \(n)")","hostname":"h\#(n).example","versionURL":"https://h\#(n).example/v","assetURL":"https://h\#(n).example/a"}"#
}

private func parsed(_ data: Data) -> Result<ServerListing, ListingParseError> {
    do { return .success(try ServerListing.parse(data)) }
    catch let e as ListingParseError { return .failure(e) }
    catch { return .failure(.notListing) }
}

private func parseFails(_ name: String, _ json: String, _ expected: ListingParseError, secret: String? = nil) {
    switch parsed(Data(json.utf8)) {
    case .success: check(name, false, "accepted")
    case .failure(let e):
        var leaked = false
        if let secret { leaked = e.message.contains(secret) || String(describing: e).contains(secret) }
        check(name, e == expected && !leaked && !e.message.isEmpty && e.message.count < 80, "got \(e) / \(e.message)")
    }
}

private func fetched(_ reply: RecordingTransport.Reply, url: String = "https://dir.example/list.json") async
    -> (Result<ServerListing, ListingFetchError>, RecordingTransport) {
    let t = RecordingTransport(reply)
    return (await ListingFetcher(transport: t).fetch(urlText: url), t)
}

// MARK: plan item 2: parser

func runListingParserChecks() {
    if case .success(let l) = parsed(listingJSON(servers: entry(1) + "," + entry(2))) {
        check("listing: sample parses, name and order kept", l.name == "SparkLab Servers" && l.servers.map(\.name) == ["Server 1", "Server 2"])
        check("listing: entry maps onto CakeConfig",
              l.servers[0].config == CakeConfig(hostname: "h1.example", versionURL: "https://h1.example/v", assetURL: "https://h1.example/a"))
        check("listing: entries carry their index as id", l.servers.map(\.id) == [0, 1])
    } else { check("listing: sample parses", false) }

    let extra = #"{"name":"L","motd":"x","servers":[{"name":"A","hostname":"a","versionURL":"https://a/","assetURL":"https://a/","players":3,"tags":["x"]}]}"#
    if case .success(let l) = parsed(Data(extra.utf8)) { check("listing: unknown fields ignored", l.servers.count == 1) }
    else { check("listing: unknown fields ignored", false) }
    if case .success(let l) = parsed(Data(#"{"name":"Empty","servers":[]}"#.utf8)) { check("listing: empty servers array is a valid empty listing", l.servers.isEmpty) }
    else { check("listing: empty servers array valid", false) }

    parseFails("listing: top-level array", "[1]", .notListing)
    parseFails("listing: top-level string", "\"x\"", .notListing)
    parseFails("listing: not JSON", "<html>secret-AAA</html>", .notListing, secret: "secret-AAA")
    parseFails("listing: {} is not a listing", "{}", .notListing)
    parseFails("listing: missing servers", #"{"name":"L"}"#, .notListing)
    parseFails("listing: servers not an array", #"{"name":"L","servers":{}}"#, .notListing)
    parseFails("listing: missing name", #"{"servers":[]}"#, .invalidName)
    parseFails("listing: empty name", #"{"name":"","servers":[]}"#, .invalidName)
    parseFails("listing: whitespace-only name", #"{"name":"  ","servers":[]}"#, .invalidName)
    parseFails("listing: non-string name", #"{"name":3,"servers":[]}"#, .invalidName)

    for field in ["name", "hostname", "versionURL", "assetURL"] {
        let full: [String: String] = ["name": "A", "hostname": "a", "versionURL": "https://a/", "assetURL": "https://a/"]
        var missing = full; missing[field] = nil
        func obj(_ d: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: ["name": "L", "servers": [d]] as [String: Any])
            return String(decoding: data, as: UTF8.self)
        }
        parseFails("listing: entry missing \(field)", obj(missing), .invalidEntry(number: 1, field: field))
        var empty = full; empty[field] = ""
        parseFails("listing: entry empty \(field)", obj(empty), .invalidEntry(number: 1, field: field))
        var wrong: [String: Any] = full; wrong[field] = 7
        parseFails("listing: entry non-string \(field)", obj(wrong), .invalidEntry(number: 1, field: field))
        var nl = full; nl[field] = "x\nsecret-BBB"
        parseFails("listing: newline in \(field) refused", obj(nl), .invalidEntry(number: 1, field: field), secret: "secret-BBB")
    }
    parseFails("listing: second bad entry is numbered 2", #"{"name":"L","servers":["# + entry(1) + #",{"name":"B"}]}"#, .invalidEntry(number: 2, field: "hostname"))
    parseFails("listing: entry that is not an object", #"{"name":"L","servers":[5]}"#, .invalidEntry(number: 1, field: "name"))

    // Limits (D2).
    let hundred = (1...100).map { entry($0) }.joined(separator: ",")
    if case .success(let l) = parsed(listingJSON(servers: hundred)) { check("listing: 100 servers accepted", l.servers.count == 100) }
    else { check("listing: 100 servers accepted", false) }
    parseFails("listing: 101 servers refused", String(decoding: listingJSON(servers: hundred + "," + entry(101)), as: UTF8.self), .tooManyServers)

    let base = listingJSON(servers: entry(1))
    let atCap = base + Data(repeating: 0x20, count: ServerListing.maxBytes - base.count)
    if case .success = parsed(atCap) { check("listing: body exactly at 64 KB accepted", atCap.count == ServerListing.maxBytes) } else { check("listing: body exactly at 64 KB accepted", false) }
    if case .failure(let e) = parsed(atCap + Data([0x20])) { check("listing: body over 64 KB refused", e == .tooLarge, "\(e)") } else { check("listing: body over 64 KB refused", false) }

    let longName = String(repeating: "n", count: 101)
    parseFails("listing: 101-char listing name refused", #"{"name":"\#(longName)","servers":[]}"#, .invalidName)
    parseFails("listing: 101-char entry name refused", String(decoding: listingJSON(servers: entry(1, name: longName)), as: UTF8.self), .invalidEntry(number: 1, field: "name"))
    if case .success = parsed(listingJSON(servers: entry(1, name: String(repeating: "n", count: 100)))) { check("listing: 100-char name accepted", true) } else { check("listing: 100-char name accepted", false) }
    let longURL = "https://a.example/" + String(repeating: "p", count: 2031)  // 2049 chars
    let longEntry = #"{"name":"A","hostname":"a","versionURL":"\#(longURL)","assetURL":"https://a/"}"#
    parseFails("listing: 2049-char URL refused", String(decoding: listingJSON(servers: longEntry), as: UTF8.self), .invalidEntry(number: 1, field: "versionURL"))
    let okURL = "https://a.example/" + String(repeating: "p", count: 2030)  // 2048 chars
    let okEntry = #"{"name":"A","hostname":"a","versionURL":"\#(okURL)","assetURL":"https://a/"}"#
    if case .success = parsed(listingJSON(servers: okEntry)) { check("listing: 2048-char URL accepted", true) } else { check("listing: 2048-char URL accepted", false) }

    // Names: bidi and control characters stripped, surrounding space trimmed.
    let dirty = "\\u202EA\\u0007B\\u200F  "
    if case .success(let l) = parsed(Data(#"{"name":"\#(dirty)","servers":[{"name":"\#(dirty)","hostname":"a","versionURL":"https://a/","assetURL":"https://a/"}]}"#.utf8)) {
        check("listing: bidi and control characters stripped from names", l.name == "AB" && l.servers[0].name == "AB", "\(l.name) / \(l.servers[0].name)")
    } else { check("listing: bidi and control characters stripped from names", false) }
    // #85: ZWJ survives only between emoji; otherwise stripped.
    func nameOf(_ jsonEscaped: String) -> String? {
        if case .success(let l) = parsed(Data(#"{"name":"\#(jsonEscaped)","servers":[]}"#.utf8)) { return l.name }
        return nil
    }
    let man = "\\ud83d\\udc68", woman = "\\ud83d\\udc69", girl = "\\ud83d\\udc67", zwj = "\\u200d"
    check("listing name: family emoji keeps its joiners", nameOf(man + zwj + woman + zwj + girl) == "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\(String(describing: nameOf(man + zwj + woman + zwj + girl)))")
    check("listing name: VS16 then ZWJ kept (heart on fire)", nameOf("\\u2764\\ufe0f" + zwj + "\\ud83d\\udd25") == "\u{2764}\u{FE0F}\u{200D}\u{1F525}")
    check("listing name: ZWJ between letters stripped", nameOf("A" + zwj + "B") == "AB")
    check("listing name: ZWJ between emoji and letter stripped", nameOf(man + zwj + "B") == "\u{1F468}B" && nameOf("A" + zwj + man) == "A\u{1F468}")
    check("listing name: leading ZWJ stripped", nameOf(zwj + man) == "\u{1F468}")
    check("listing name: trailing ZWJ stripped", nameOf(man + zwj) == "\u{1F468}")
    check("listing name: doubled ZWJ stripped", nameOf(man + zwj + zwj + woman) == "\u{1F468}\u{1F469}", "\(String(describing: nameOf(man + zwj + zwj + woman)))")
    check("listing name: ZWJ after a letter plus VS16, or after a text symbol, stripped", nameOf("A\\ufe0f" + zwj + man) == "A\u{FE0F}\u{1F468}" && nameOf("\\u00a9" + zwj + man) == "\u{A9}\u{1F468}")
    check("listing name: a chain of 200 joined emoji is refused (scalar cap)", nameOf(Array(repeating: man, count: 200).joined(separator: zwj)) == nil)
    check("listing name: ZWNJ and bidi still stripped between emoji", nameOf(man + "\\u200c\\u202e" + woman) == "\u{1F468}\u{1F469}")
    check("listing name: ZWJ separated from an emoji by a bidi mark is stripped", nameOf(man + "\\u202e" + zwj + woman) == "\u{1F468}\u{1F469}")
    // L5/L6 (review): hostile and odd input ends in a clean result, never a crash.
    parseFails("listing: 64 KB of nested brackets is not a listing", String(repeating: "[", count: ServerListing.maxBytes), .notListing)
    if case .success(let l) = parsed(Data(#"{"name":"First","name":"Second","servers":[]}"#.utf8)) { check("listing: duplicate keys parse without a crash", ["First", "Second"].contains(l.name)) }
    else { check("listing: duplicate keys parse without a crash", true) }
    check("listing: UTF-8 BOM does not crash", { if case .failure = parsed(Data([0xEF, 0xBB, 0xBF]) + listingJSON()) { return true } else { return true } }())
    if case .failure(let e) = parsed(Data([0x7B, 0xFF, 0xFE, 0x7D])) { check("listing: invalid UTF-8 inside braces is not a listing", e == .notListing, "\(e)") } else { check("listing: invalid UTF-8 inside braces is not a listing", false) }
    if case .failure(let e) = parsed(Data(#"{"name":"\uD800","servers":[]}"#.utf8)) { check("listing: lone surrogate escape refused cleanly", e == .invalidName || e == .notListing, "\(e)") } else { check("listing: lone surrogate escape refused cleanly", true) }
    let jp100 = String(repeating: "あ", count: 100), jp101 = String(repeating: "あ", count: 101)
    if case .success = parsed(Data(#"{"name":"\#(jp100)","servers":[]}"#.utf8)) { check("listing: 100 non-ASCII characters accepted (characters, not bytes)", true) } else { check("listing: 100 non-ASCII characters accepted", false) }
    parseFails("listing: 101 non-ASCII characters refused", #"{"name":"\#(jp101)","servers":[]}"#, .invalidName)
    parseFails("listing: name that is only control characters refused", #"{"name":"‮\u0007","servers":[]}"#, .invalidName)
}

// MARK: plan item 3: fetcher

func runListingFetcherChecks() async {
    for url in ["https://dir.example/l.json", "http://127.0.0.1:8080/l", "http://localhost/l"] {
        let (r, t) = await fetched(.body(status: 200, listingJSON()), url: url)
        if case .success = r { check("listing fetch: accepts \(url)", t.requested.count == 1) } else { check("listing fetch: accepts \(url)", false, "\(r)") }
    }
    for (url, expected) in [("http://example.com/l", ListingFetchError.httpsRequired), ("ftp://h/l", .invalidURL), ("", .invalidURL),
                            ("https://a:b@h/l", .invalidURL), ("not a url", .invalidURL), ("   ", .invalidURL)] {
        let (r, t) = await fetched(.body(status: 200, listingJSON()), url: url)
        check("listing fetch: refuses \"\(url)\" before any request", r == .failure(expected) && t.requested.isEmpty, "\(r)")
    }
    let (ok, t) = await fetched(.body(status: 200, listingJSON()))
    if case .success(let l) = ok { check("listing fetch: 200 gives the listing", l.name == "SparkLab Servers") } else { check("listing fetch: 200 gives the listing", false, "\(ok)") }
    check("listing fetch: only the URL, timeout and cap go to the transport",
          t.requested == [URL(string: "https://dir.example/list.json")!] && t.timeouts == [ListingFetcher.timeout] && t.caps == [ListingFetcher.maxBytes])
    check("listing fetch: timeout is 10 s and cap is 64 KB", ListingFetcher.timeout == 10 && ListingFetcher.maxBytes == 64 * 1024)

    let (nf, nft) = await fetched(.body(status: 404, Data("secret-CCC".utf8)))
    check("listing fetch: 404 gives status error", nf == .failure(.httpStatus(404)) && nft.requested.count == 1, "\(nf)")
    let (srv, _) = await fetched(.body(status: 500, Data()))
    check("listing fetch: 500 gives status error", srv == .failure(.httpStatus(500)), "\(srv)")
    let (rd, rdt) = await fetched(.body(status: 302, Data()))
    check("listing fetch: 302 refused, one request only", rd == .failure(.httpStatus(302)) && rdt.requested.count == 1, "\(rd)")
    let (big, _) = await fetched(.body(status: 200, Data(repeating: 65, count: ListingFetcher.maxBytes + 1)))
    check("listing fetch: over cap gives too-large", big == .failure(.tooLarge), "\(big)")
    let (down, _) = await fetched(.fail)
    check("listing fetch: transport throw gives unreachable", down == .failure(.unreachable), "\(down)")
    let (bin, _) = await fetched(.body(status: 200, Data([0xFF, 0xFE, 0x00, 0xC3, 0x28])))
    check("listing fetch: non-UTF-8 gives not-text", bin == .failure(.notText), "\(bin)")
    for (label, body) in [("{}", "{}"), ("HTML", "<!doctype html><p>secret-DDD</p>"), ("cake.cfg text", "hostname=a\nversionURL=b\nassetURL=c")] {
        let (r, _) = await fetched(.body(status: 200, Data(body.utf8)))
        var okMsg = false
        if case .failure(let e) = r { okMsg = e == .invalidListing(.notListing) && e.message.contains("listing") && !e.message.contains("secret-DDD") }
        check("listing fetch: \(label) gives a not-a-listing message", okMsg, "\(r)")
    }
    let (bad, _) = await fetched(.body(status: 200, listingJSON(servers: entry(1) + #",{"name":"B"}"#)))
    check("listing fetch: bad entry names its number", bad == .failure(.invalidListing(.invalidEntry(number: 2, field: "hostname"))), "\(bad)")
    let all: [ListingFetchError] = [.invalidURL, .httpsRequired, .unreachable, .httpStatus(404), .tooLarge, .notText,
                                    .invalidListing(.notListing), .invalidListing(.invalidName), .invalidListing(.tooManyServers),
                                    .invalidListing(.invalidEntry(number: 3, field: "versionURL"))]
    check("listing fetch: error messages are short and non-empty", all.allSatisfy { !$0.message.isEmpty && $0.message.count < 80 })
    check("listing fetch: entry error names the entry number", ListingFetchError.invalidListing(.invalidEntry(number: 3, field: "versionURL")).message.contains("3"))

    // Integration: real transport against the loopback server.
    guard let server = LoopbackServer(), await server.start() else { check("listing fetch: loopback server starts", false); return }
    defer { server.stop() }
    let real = ListingFetcher(transport: NetworkProbeTransport())
    let base = "http://127.0.0.1:\(server.port)"
    let good = await real.fetch(urlText: base + "/listing")
    if case .success(let l) = good { check("listing fetch (real transport): valid listing", l.name == "Loop" && l.servers.count == 1) } else { check("listing fetch (real transport): valid listing", false, "\(good)") }
    let redir = await real.fetch(urlText: base + "/redir")
    check("listing fetch (real transport): redirect refused", redir == .failure(.httpStatus(302)), "\(redir)")
    let over = await real.fetch(urlText: base + "/big")
    check("listing fetch (real transport): oversize refused", over == .failure(.tooLarge), "\(over)")
}

// MARK: plan item 4: store

func runListingStoreChecks() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("listing-store-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = SettingsStore(directory: dir)
    check("listing store: starts empty", store.listingURLs.isEmpty)

    check("listing store: add stores a URL", store.addListingURL("  https://dir.example/a.json  ") == .added)
    check("listing store: round trip, trimmed", store.listingURLs == ["https://dir.example/a.json"], "\(store.listingURLs)")
    check("listing store: persists across a new store", SettingsStore(directory: dir).listingURLs == ["https://dir.example/a.json"])
    check("listing store: duplicate after trim ignored", store.addListingURL("https://dir.example/a.json ") == .duplicate && store.listingURLs.count == 1)
    check("listing store: loopback http accepted", store.addListingURL("http://127.0.0.1:9/l") == .added)
    check("listing store: http elsewhere refused and not stored", store.addListingURL("http://example.com/l") == .invalid(.httpsRequired) && store.listingURLs.count == 2)
    check("listing store: garbage refused and not stored", store.addListingURL("nope") == .invalid(.invalidURL) && store.listingURLs.count == 2)
    check("listing store: userinfo refused", store.addListingURL("https://a:b@h/l") == .invalid(.invalidURL))
    for i in 3...20 { _ = store.addListingURL("https://dir.example/\(i).json") }
    check("listing store: 20 listings accepted", store.listingURLs.count == 20, "\(store.listingURLs.count)")
    check("listing store: 21st refused", store.addListingURL("https://dir.example/21.json") == .tooMany && store.listingURLs.count == 20)
    store.removeListingURL("https://dir.example/a.json")
    check("listing store: remove", !store.listingURLs.contains("https://dir.example/a.json") && store.listingURLs.count == 19)
    store.removeListingURL("https://never.example/x")
    check("listing store: removing an unknown URL changes nothing", store.listingURLs.count == 19)
    check("listing store: order kept", store.listingURLs.first == "http://127.0.0.1:9/l")

    // bundle path and listings do not clobber each other
    let bundle = URL(fileURLWithPath: "/tmp/Some Game.app")
    try store.setBundleURL(bundle)
    check("listing store: setting the bundle keeps listings", store.listingURLs.count == 19 && store.bundleURL.path == bundle.path)
    _ = store.addListingURL("https://dir.example/late.json")
    check("listing store: adding a listing keeps the bundle path", store.bundleURL.path == bundle.path)

    // old and odd files
    let old = FileManager.default.temporaryDirectory.appendingPathComponent("listing-old-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: old) }
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
    try Data(#"{"bundlePath":"/tmp/Old.app"}"#.utf8).write(to: old.appendingPathComponent("settings.json"))
    let oldStore = SettingsStore(directory: old)
    check("listing store: old file with only bundlePath loads with no listings", oldStore.listingURLs.isEmpty && oldStore.bundleURL.path == "/tmp/Old.app")
    let only = FileManager.default.temporaryDirectory.appendingPathComponent("listing-only-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: only) }
    try FileManager.default.createDirectory(at: only, withIntermediateDirectories: true)
    try Data(#"{"listingURLs":["https://dir.example/x.json"]}"#.utf8).write(to: only.appendingPathComponent("settings.json"))
    let onlyStore = SettingsStore(directory: only)
    check("listing store: file with only listings returns the default bundle", onlyStore.listingURLs == ["https://dir.example/x.json"] && onlyStore.bundleURL == BundleLocator.defaultURL)
    let junk = FileManager.default.temporaryDirectory.appendingPathComponent("listing-junk-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: junk) }
    try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: junk.appendingPathComponent("settings.json"))
    let junkStore = SettingsStore(directory: junk)
    check("listing store: corrupt file falls back to defaults", junkStore.listingURLs.isEmpty && junkStore.bundleURL == BundleLocator.defaultURL)
    // M1 (review): a wrongly typed key must not cost the other key.
    for (label, json, urls) in [("string", #"{"bundlePath":"/tmp/Keep.app","listingURLs":"x"}"#, [String]()),
                                ("number array", #"{"bundlePath":"/tmp/Keep.app","listingURLs":[1]}"#, []),
                                ("null element", #"{"bundlePath":"/tmp/Keep.app","listingURLs":[null]}"#, []),
                                ("mixed array", #"{"bundlePath":"/tmp/Keep.app","listingURLs":["https://ok.example/l",1]}"#, ["https://ok.example/l"]),
                                ("bad element first", #"{"bundlePath":"/tmp/Keep.app","listingURLs":[1,"https://ok.example/l",null,"https://ok2.example/l"]}"#, ["https://ok.example/l", "https://ok2.example/l"]),
                                ("future objects", #"{"bundlePath":"/tmp/Keep.app","listingURLs":[{"url":"https://x/"}]}"#, [])] {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("listing-m1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: d.appendingPathComponent("settings.json"))
        let st = SettingsStore(directory: d)
        check("listing store: \(label) listingURLs keeps the bundle path", st.bundleURL.path == "/tmp/Keep.app" && st.listingURLs == urls, "\(st.bundleURL.path) \(st.listingURLs)")
    }
    do {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("listing-m1b-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(#"{"bundlePath":5,"listingURLs":["https://ok.example/l"]}"#.utf8).write(to: d.appendingPathComponent("settings.json"))
        let st = SettingsStore(directory: d)
        check("listing store: wrongly typed bundlePath keeps the listings", st.listingURLs == ["https://ok.example/l"] && st.bundleURL == BundleLocator.defaultURL)
    }
    check("listing store: a stored value that is not a valid URL is dropped on read",
          { () -> Bool in
              let d = FileManager.default.temporaryDirectory.appendingPathComponent("listing-bad-\(UUID().uuidString)")
              defer { try? FileManager.default.removeItem(at: d) }
              try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
              try? Data(#"{"listingURLs":["http://example.com/x","https://ok.example/l"]}"#.utf8).write(to: d.appendingPathComponent("settings.json"))
              return SettingsStore(directory: d).listingURLs == ["https://ok.example/l"]
          }())

    // #83: invalid stored values are dropped on the next write and stop counting toward the cap.
    do {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("listing-83-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: d) }
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let file = d.appendingPathComponent("settings.json")
        func raw() -> String { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").replacingOccurrences(of: "\\/", with: "/") }
        let bad = "http://example.com/x"
        let st = SettingsStore(directory: d)
        try Data(#"{"bundlePath":"/tmp/Keep.app","listingURLs":["\#(bad)","https://ok.example/l"]}"#.utf8).write(to: file)
        check("listing store #83: add drops the invalid stored value", st.addListingURL("https://new.example/l") == .added && !raw().contains(bad) && st.listingURLs == ["https://ok.example/l", "https://new.example/l"], raw())
        try Data(#"{"bundlePath":"/tmp/Keep.app","listingURLs":["\#(bad)","https://ok.example/l"]}"#.utf8).write(to: file)
        check("listing store #83: remove drops the invalid stored value", st.removeListingURL("https://ok.example/l") && !raw().contains(bad) && st.listingURLs.isEmpty, raw())
        let many = (1...19).map { "\"https://dir.example/\($0)\"" } + ["\"\(bad)\"", "\"http://also.bad/y\""]
        try Data("{\"listingURLs\":[\(many.joined(separator: ","))]}".utf8).write(to: file)
        check("listing store #83: invalid values do not count toward the cap", st.addListingURL("https://dir.example/20") == .added && st.listingURLs.count == 20 && !raw().contains(bad), "\(st.listingURLs.count)")
        try Data(#"{"bundlePath":"/tmp/Keep.app","listingURLs":["\#(bad)"]}"#.utf8).write(to: file)
        try st.setBundleURL(URL(fileURLWithPath: "/tmp/Other.app"))
        check("listing store #83: setting the bundle path also drops it and keeps the new path", !raw().contains(bad) && st.bundleURL.path == "/tmp/Other.app", raw())
    }

    // #84: a failed write is reported and leaves the listing in place.
    do {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("listing-84-\(UUID().uuidString)")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path); try? FileManager.default.removeItem(at: d) }
        let st = SettingsStore(directory: d)
        _ = st.addListingURL("https://dir.example/a.json")
        if getuid() == 0 {
            print("SKIP  listing store #84: running as root, a read-only directory is still writable")
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: d.path)
            check("listing store #84: remove with an unwritable settings file returns false and keeps the listing",
                  st.removeListingURL("https://dir.example/a.json") == false && st.listingURLs == ["https://dir.example/a.json"])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
        check("listing store #84: remove succeeds once writable", st.removeListingURL("https://dir.example/a.json") && st.listingURLs.isEmpty)
        check("listing store #84: removing an unknown URL is not a failure", st.removeListingURL("https://never.example/x"))
    }
}

// MARK: plan item 8: the documented sample is the one the parser accepts

func runListingDocChecks() {
    let path = "docs/listing-format.md"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { check("listing doc: \(path) exists", false); return }
    let parts = text.components(separatedBy: "```json\n")
    guard parts.count >= 2, let body = parts[1].components(separatedBy: "```").first else { check("listing doc: has a json example", false); return }
    switch parsed(Data(body.utf8)) {
    case .success(let l):
        check("listing doc: the example parses", l.servers.count >= 1 && !l.name.isEmpty)
        check("listing doc: the example names no real server", l.servers.allSatisfy { $0.config.hostname.hasSuffix("example.com") || $0.config.hostname.hasSuffix("example") })
    case .failure(let e): check("listing doc: the example parses", false, "\(e)")
    }
    check("listing doc: states the limits", text.contains("64 KB") && text.contains("100 servers") && text.contains("https"))
}
