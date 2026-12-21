import Foundation

/// MVP 0.13.0 plan item 3 (#75): the test server's compose healthcheck covers the game port as well as the HTTP port.
func runTestServerChecks() {
    guard let compose = try? String(contentsOfFile: "test-server/compose.yaml", encoding: .utf8) else {
        check("test-server: compose.yaml is readable from the repository root", false); return
    }
    let line = compose.split(separator: "\n").first { $0.contains("test:") && $0.contains("create_connection") }
    check("test-server: healthcheck connects to the HTTP port 8000", line?.contains("8000") == true, "line: \(String(describing: line))")
    check("test-server: healthcheck connects to the game port 39389", line?.contains("39389") == true, "line: \(String(describing: line))")
}
