import Foundation
import Network

/// Real `ProbeTransport`: `URLSession` for GETs, `NWConnection` for the TCP check. System frameworks only.
/// Read-only: GET with no body, no cookies, no credentials, no cache. Redirects are not followed.
public struct NetworkProbeTransport: ProbeTransport {
    public init() {}

    public func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        let start = ContinuousClock.now
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var body = Data()
        // Read one byte past the cap so the caller can tell "exactly at cap" from "over".
        for try await byte in bytes {
            body.append(byte)
            if body.count > maxBytes { break }
        }
        let elapsed = start.duration(to: .now)
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        return ProbeHTTPResponse(statusCode: http.statusCode, body: body, finalURL: http.url ?? url, elapsedMs: ms)
    }

    public func tcpConnect(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), !host.isEmpty else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let gate = OnceGate()
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let finish: @Sendable (Bool) -> Void = { ok in
                if gate.claim() { connection.cancel(); cont.resume(returning: ok) }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: finish(false) // no route or refused: do not wait for a retry
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "probe.tcp"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }
}

/// Refuses every redirect: the 3xx response is returned as-is, so the status is not 200 and no other host is contacted.
private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.withLock { if claimed { return false }; claimed = true; return true } }
}
