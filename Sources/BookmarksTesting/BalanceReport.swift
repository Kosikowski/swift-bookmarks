/// How the starts and stops a ``FakeBookmarkEngine`` saw line up.
public struct BalanceReport: Sendable, Equatable, CustomStringConvertible {
    /// Starts without a matching stop, per path.
    public let outstanding: [String: Int]
    /// Stops that had no start to balance.
    public let unbalancedStops: [String]
    /// Starts on URLs whose path the engine never gave out, which usually means a URL was
    /// rebuilt from a path. A URL rebuilt for a path the engine did give out isn't caught:
    /// the engine knows paths, not URL instances.
    public let startsOnUnissuedURLs: [String]

    /// Whether every start was balanced by exactly one stop.
    public var isBalanced: Bool {
        outstanding.isEmpty && unbalancedStops.isEmpty
    }

    /// Whether access is balanced and no start was tried on a URL the engine didn't give out.
    public var isClean: Bool {
        isBalanced && startsOnUnissuedURLs.isEmpty
    }

    public var description: String {
        var parts: [String] = []
        if !outstanding.isEmpty {
            parts.append("outstanding: " + outstanding.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))
        }
        if !unbalancedStops.isEmpty {
            parts.append("unbalanced stops: " + unbalancedStops.joined(separator: ", "))
        }
        if !startsOnUnissuedURLs.isEmpty {
            parts.append("starts on unissued URLs: " + startsOnUnissuedURLs.joined(separator: ", "))
        }
        return parts.isEmpty ? "balanced" : parts.joined(separator: "; ")
    }
}
