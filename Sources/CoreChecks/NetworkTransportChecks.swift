import Foundation
import Network
import LauncherCore

/// Minimal loopback HTTP server for integration checks of the real transport.
final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback.server")
    private(set) var port: Int = 0

    init?() {
        guard let l = try? NWListener(using: .tcp, on: .any) else { return nil }
        listener = l
    }

    func start() async -> Bool {
        listener.newConnectionHandler = { [queue] conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let reply: Data?
                switch path {
                case "/health":
                    reply = Self.http(200, body: Data(#"{"status":"ok","ready":true}"#.utf8))
                case "/listing":
                    reply = Self.http(200, body: Data(#"{"name":"Loop","servers":[{"name":"A","hostname":"a.example","versionURL":"https://a.example/","assetURL":"https://a.example/"}]}"#.utf8))
                case "/headers":
                    reply = Self.http(200, body: Data(request.utf8)) // echoes the raw request so checks can see the headers sent
                case "/big":
                    reply = Self.http(200, body: Data(repeating: 0x41, count: ServerProbe.maxBytes + 500))
                case "/redir":
                    reply = Self.http(302, body: Data(), extra: "Location: http://localhost:1/health\r\n")
                case "/chunked":
                    // No Content-Length: forces the streaming cap rather than the declared-length shortcut.
                    var d = Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8)
                    d.append(Data(repeating: 0x41, count: ServerProbe.maxBytes + 500))
                    reply = d
                case "/drip":
                    // Header now, then one byte every 300 ms: idle timeout never fires, total timeout must.
                    conn.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                    for i in 1...20 {
                        queue.asyncAfter(deadline: .now() + .milliseconds(300 * i)) {
                            conn.send(content: Data("x".utf8), completion: .contentProcessed { _ in })
                        }
                    }
                    reply = nil
                case let p where p.hasPrefix("/exact/") || p.hasPrefix("/over/") || p.hasPrefix("/undecl/"):
                    // #52: health bodies of exactly cap, cap+1 declared, cap+1 undeclared; everything else is a plain 404.
                    guard p.hasSuffix("/health") else { reply = Self.http(404, body: Data()); break }
                    let json = Data(#"{"status":"ok","ready":true}"#.utf8)
                    func padded(_ n: Int) -> Data { json + Data(repeating: 0x20, count: n - json.count) }
                    if p.hasPrefix("/exact/") { reply = Self.http(200, body: padded(ServerProbe.maxBytes)) }
                    else if p.hasPrefix("/over/") { reply = Self.http(200, body: padded(ServerProbe.maxBytes + 1)) }
                    else { reply = Data("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".utf8) + padded(ServerProbe.maxBytes + 1) }
                default: reply = nil // never answers: exercises the timeout
                }
                if let reply { conn.send(content: reply, completion: .contentProcessed { _ in conn.cancel() }) }
            }
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let gate = Gate()
            listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    port = Int(listener.port?.rawValue ?? 0)
                    if gate.claim() { cont.resume(returning: port != 0) }
                case .failed: if gate.claim() { cont.resume(returning: false) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    static func http(_ status: Int, body: Data, extra: String = "") -> Data {
        var d = Data("HTTP/1.1 \(status) X\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\(extra)\r\n".utf8)
        d.append(body)
        return d
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
    }
}

func runNetworkTransportChecks() async {
    guard let server = LoopbackServer(), await server.start() else {
        check("transport: loopback server starts", false); return
    }
    defer { server.stop() }
    let t = NetworkProbeTransport()
    let base = "http://127.0.0.1:\(server.port)"

    do {
        let r = try await t.get(URL(string: "\(base)/health")!, timeout: 2, maxBytes: ServerProbe.maxBytes)
        check("transport: GET 200 + body", r.statusCode == 200 && String(decoding: r.body, as: UTF8.self).contains("ready"))
        check("transport: elapsedMs measured", r.elapsedMs >= 0 && r.elapsedMs < 2000, "got \(r.elapsedMs)")
    } catch { check("transport: GET 200", false, "\(error)") }

    do {
        let r = try await t.get(URL(string: "\(base)/big")!, timeout: 2, maxBytes: ServerProbe.maxBytes)
        check("transport: body read stops just past the cap", r.body.count == ServerProbe.maxBytes + 1, "got \(r.body.count)")
    } catch { check("transport: oversize GET", false, "\(error)") }

    do {
        let r = try await t.get(URL(string: "\(base)/chunked")!, timeout: 2, maxBytes: ServerProbe.maxBytes)
        check("transport: streaming body read stops just past the cap", r.body.count == ServerProbe.maxBytes + 1, "got \(r.body.count)")
    } catch { check("transport: chunked oversize GET", false, "\(error)") }

    let drip0 = Date()
    do {
        _ = try await t.get(URL(string: "\(base)/drip")!, timeout: 1, maxBytes: ServerProbe.maxBytes)
        check("transport: slow drip hits the total timeout", false, "no error after \(Date().timeIntervalSince(drip0))s")
    } catch {
        let took = Date().timeIntervalSince(drip0)
        check("transport: slow drip hits the total timeout", took < 2.5, "took \(took)s")
    }

    do {
        let r = try await t.get(URL(string: "\(base)/redir")!, timeout: 2, maxBytes: ServerProbe.maxBytes)
        check("transport: redirect not followed", r.statusCode == 302, "got \(r.statusCode)")
    } catch { check("transport: redirect", false, "\(error)") }

    let start0 = Date()
    do {
        _ = try await t.get(URL(string: "\(base)/hang")!, timeout: 0.5, maxBytes: ServerProbe.maxBytes)
        check("transport: hanging server times out", false, "no error")
    } catch {
        check("transport: hanging server times out", Date().timeIntervalSince(start0) < 3, "\(error)")
    }

    do {
        let r = try await t.get(URL(string: "\(base)/headers")!, timeout: 2, maxBytes: ServerProbe.maxBytes,
                                headers: ["Accept": "application/vnd.github+json", "User-Agent": "SparkLabLauncher"])
        let echoed = String(decoding: r.body, as: UTF8.self).lowercased()
        check("transport: extra headers are sent", echoed.contains("accept: application/vnd.github+json") && echoed.contains("user-agent: sparklablauncher"), echoed)
        check("transport: no cookies or credentials sent", !echoed.contains("cookie:") && !echoed.contains("authorization:"), echoed)
        let plain = try await t.get(URL(string: "\(base)/headers")!, timeout: 2, maxBytes: ServerProbe.maxBytes)
        check("transport: probe GET without headers unchanged (no Accept override)",
              !String(decoding: plain.body, as: UTF8.self).lowercased().contains("application/vnd.github"))
    } catch { check("transport: headers GET", false, "\(error)") }

    check("transport: TCP open port -> true", await t.tcpConnect(host: "127.0.0.1", port: server.port, timeout: 2))
    server.stop()
    check("transport: TCP closed port -> false", await t.tcpConnect(host: "127.0.0.1", port: 1, timeout: 2) == false)
    check("transport: TCP empty host -> false", await t.tcpConnect(host: "", port: 39389, timeout: 1) == false)

    // #52 (tests 13, 14): the cap holds through the probe with the real transport, declared or not.
    if let s3 = LoopbackServer(), await s3.start() {
        let probe = ServerProbe(transport: t)
        let b3 = "http://127.0.0.1:\(s3.port)"
        let exact = await probe.probe(versionURL: "\(b3)/exact/", hostname: "127.0.0.1")
        check("cap: a health body of exactly the cap is accepted", exact.state == .online || exact.state == .partial, "got \(exact)")
        let over = await probe.probe(versionURL: "\(b3)/over/", hostname: "127.0.0.1")
        check("cap: a declared cap+1 body is not valid", over.state == .offline && over.reason == "response too large", "got \(over)")
        let undecl = await probe.probe(versionURL: "\(b3)/undecl/", hostname: "127.0.0.1")
        check("cap: an undeclared cap+1 body is not valid", undecl.state == .offline && undecl.reason == "response too large", "got \(undecl)")
        s3.stop()
    }

    // #51 (test 15): the game port is a listener this check opens, so the result never depends on the machine.
    if let s2 = LoopbackServer(), await s2.start() {
        let probe = ServerProbe(transport: t)
        let url = "http://127.0.0.1:\(s2.port)/"
        if let gate = GamePortListener(), await gate.start() {
            let up = await probe.probe(versionURL: url, hostname: "127.0.0.1")
            check("probe+transport: health ok and game port open -> online, latency set", up.state == .online && up.latencyMs != nil, "got \(up)")
            gate.stop()
            // Cancelling a listener is asynchronous: wait until the port really refuses.
            _ = await until { await t.tcpConnect(host: "127.0.0.1", port: ServerProbe.gamePort, timeout: 1) == false }
            let down = await probe.probe(versionURL: url, hostname: "127.0.0.1")
            check("probe+transport: health ok and game port closed -> partial", down.state == .partial, "got \(down)")
        } else {
            print("SKIP  probe+transport: game port \(ServerProbe.gamePort) is already in use on this machine")
        }
        s2.stop()
    }

    // #183 (test 1): another process bound only to loopback must stop the listener from starting.
    // A free ephemeral port is used, so this runs even where 39389 is taken (the Docker test server).
    if let holder = LoopbackPortHolder(port: 0) {
        if let l = GamePortListener(port: holder.port) {
            let started = await l.start()
            check("game-port listener: does not start while a loopback-only socket holds the port", !started)
            l.stop()
        } else {
            check("game-port listener: does not start while a loopback-only socket holds the port", true)
        }
        holder.close()
    } else {
        print("SKIP  game-port listener: could not open a loopback socket")
    }
}

/// A loopback-only TCP socket on `port` (0 = any free port), SO_REUSEADDR set as most servers do. nil when it cannot be opened.
final class LoopbackPortHolder {
    private var fd: Int32
    let port: Int
    init?(port: Int) {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var on: Int32 = 1
        _ = setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))   // like most servers
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(s, 1) == 0 else { Darwin.close(s); return nil }
        var actual = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        self.fd = s
        self.port = Int(UInt16(bigEndian: actual.sin_port))
    }
    func close() { if fd >= 0 { Darwin.close(fd); fd = -1 } }
    deinit { close() }
}

/// Listens on the game port 39389 by default (loopback checks only); nil or `start() == false` when the port is taken.
final class GamePortListener: @unchecked Sendable {
    private let listener: NWListener
    init?(port portNumber: Int = ServerProbe.gamePort) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(portNumber)),
              let l = try? NWListener(using: Self.loopbackOnly(port)) else { return nil }
        listener = l
    }
    /// Loopback only and no endpoint reuse, so a second process on the same loopback port makes `start()` fail instead of sharing it (#183).
    private static func loopbackOnly(_ port: NWEndpoint.Port) -> NWParameters {
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = false
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        return p
    }
    func start() async -> Bool {
        listener.newConnectionHandler = { $0.cancel() }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let lock = NSLock(); nonisolated(unsafe) var done = false
            let finish: @Sendable (Bool) -> Void = { ok in
                let first = lock.withLock { () -> Bool in if done { return false }; done = true; return true }
                if first { cont.resume(returning: ok) }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            listener.start(queue: DispatchQueue(label: "gameport.listener"))
        }
    }
    func stop() { listener.cancel() }
}
