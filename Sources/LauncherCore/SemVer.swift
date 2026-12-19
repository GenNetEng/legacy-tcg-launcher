import Foundation

/// A strict `MAJOR.MINOR.PATCH[-pre.release]` version with an optional leading `v`. Build metadata (`+`) is refused.
/// Used to compare the launcher's own version with release tags; text from the network must pass `parse` before it is shown.
public struct SemVer: Equatable, Comparable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// Dot-separated pre-release identifiers, empty for a normal release.
    public let pre: [String]

    private static let maxNumberDigits = 9
    private static let maxPreLength = 32

    public static func parse(_ text: String) -> SemVer? {
        var s = Substring(text)
        if s.hasPrefix("v") { s = s.dropFirst() }
        guard s.utf8.count <= 64, !s.isEmpty else { return nil }
        let halves = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let core = halves.first else { return nil }
        let nums = core.split(separator: ".", omittingEmptySubsequences: false)
        guard nums.count == 3 else { return nil }
        var parts: [Int] = []
        for n in nums {
            guard let v = number(n) else { return nil }
            parts.append(v)
        }
        var pre: [String] = []
        if halves.count == 2 {
            let tail = halves[1]
            guard !tail.isEmpty, tail.count <= maxPreLength else { return nil }
            for id in tail.split(separator: ".", omittingEmptySubsequences: false) {
                guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
                if id.allSatisfy(\.isNumber), id.count > 1, id.first == "0" { return nil }
                if id.allSatisfy(\.isNumber), id.count > maxNumberDigits { return nil }
                pre.append(String(id))
            }
        }
        return SemVer(major: parts[0], minor: parts[1], patch: parts[2], pre: pre)
    }

    private static func number(_ s: Substring) -> Int? {
        guard !s.isEmpty, s.count <= maxNumberDigits, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        if s.count > 1, s.first == "0" { return nil } // no leading zeros, as in semver.org
        return Int(s)
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (pre.isEmpty ? "" : "-" + pre.joined(separator: "."))
    }

    public static func < (a: SemVer, b: SemVer) -> Bool {
        if (a.major, a.minor, a.patch) != (b.major, b.minor, b.patch) { return (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }
        if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty } // a pre-release is below its release
        for (x, y) in zip(a.pre, b.pre) where x != y {
            let xNum = x.allSatisfy(\.isNumber), yNum = y.allSatisfy(\.isNumber)
            switch (xNum ? Int(x) : nil, yNum ? Int(y) : nil) {
            case let (i?, j?): return i < j
            case (_?, nil): return true   // numeric identifiers sort below text
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.pre.count < b.pre.count
    }
}
