import Foundation
import Network

/// Real `ProbeTransport`: `URLSession` for GETs, `NWConnection` for the TCP check. System frameworks only.
/// Read-only: GET with no body, no cookies, no credentials, no cache. Redirects are not followed.
public struct NetworkProbeTransport: ProbeTransport, UpdateTransport {
    public init() {}

    public func get(_ url: URL, timeout: TimeInterval, maxBytes: Int) async throws -> ProbeHTTPResponse {
        try await get(url, timeout: timeout, maxBytes: maxBytes, headers: [:])
    }

    /// Same GET with fixed request headers (the update check sets Accept and User-Agent). No cookies, credentials or cache either way.
    public func get(_ url: URL, timeout: TimeInterval, maxBytes: Int, headers: [String: String]) async throws -> ProbeHTTPResponse {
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
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let start = ContinuousClock.now
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // Declared length over the cap: do not read at all (the probe treats this as too large).
        if http.expectedContentLength > Int64(maxBytes) {
            return ProbeHTTPResponse(statusCode: http.statusCode, body: Data(count: maxBytes + 1),
                                     finalURL: http.url ?? url, elapsedMs: 0)
        }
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
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                let done: @Sendable (Bool) -> Void = { ok in
                    if gate.claim() { connection.stateUpdateHandler = nil; connection.cancel(); cont.resume(returning: ok) }
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: done(true)
                    case .failed, .cancelled: done(false)
                    case .waiting: done(false) // no route or refused: do not wait for a retry
                    default: break
                    }
                }
                if Task.isCancelled { done(false); return }
                connection.start(queue: DispatchQueue(label: "probe.tcp"))
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { done(false) }
            }
        } onCancel: {
            connection.cancel() // fires .cancelled -> done(false)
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
