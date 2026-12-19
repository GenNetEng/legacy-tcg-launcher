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

    // End to end through ServerProbe with the real transport.
    if let s2 = LoopbackServer(), await s2.start() {
        let status = await ServerProbe(transport: t).probe(versionURL: "http://127.0.0.1:\(s2.port)/", hostname: "127.0.0.1")
        // Game port 39389 is whatever the machine has (the Docker test server may be up), so accept either.
        check("probe+transport: health ok -> online or partial, latency set",
              (status.state == .online || status.state == .partial) && status.latencyMs != nil, "got \(status)")
        s2.stop()
    }
}
