public import Foundation
import Synchronization

/// Tracks active access per key so each item is started once, however many leases hold it.
///
/// Keys identify items, not URLs: two URLs for the same bookmark share one system start, and a
/// rescan or re-resolve while access is active reuses it instead of starting again. The
/// registry is synchronous and safe to use from any thread. Its scopes count towards its
/// ledger, which covers the whole process.
public final class AccessRegistry<Key: Hashable & Sendable>: Sendable {
    /// The ledger the registry's scopes are counted in.
    public let ledger: ScopeLedger
    private let engine: any BookmarkEngine
    private struct State {
        var handles: [Key: ScopeHandle] = [:]
        /// Handles whose key was detached while leases still held them. They stay here until
        /// they go idle, so ``endAll()`` and ``startedScopeCount`` still reach them.
        var detached: [ObjectIdentifier: ScopeHandle] = [:]
    }

    private let state = Mutex(State())

    /// Creates a registry.
    public init(engine: any BookmarkEngine, ledger: ScopeLedger = .shared) {
        self.engine = engine
        self.ledger = ledger
    }

    /// A new lease on the item's active access, or `nil` when the item isn't currently leased.
    public func activeLease(for key: Key) -> AccessLease? {
        // Joining only current holders means a handle that went idle, with its stop issued,
        // is never started again this way.
        state.withLock { state in
            state.handles[key].flatMap { AccessLease(activeHandle: $0) }
        }
    }

    /// A lease on the resolved item for `key`, reusing the active access for `key` when there
    /// is one.
    ///
    /// When `key` is already active, `resolved` isn't used, so the system start isn't repeated.
    /// An unused implicit start taken during resolution moves to the registry, so it's
    /// balanced by the registry's leases.
    public func lease(for key: Key, resolved: ResolvedBookmark) -> AccessLease {
        lease(
            for: key,
            url: resolved.url,
            access: resolved.handle.access,
            isCaseSensitive: resolved.handle.path.isCaseSensitive
        ) {
            resolved.handle.transferUnusedStart()
        }
    }

    func lease(
        for key: Key,
        url: URL,
        access: AccessMode? = .readWrite,
        isCaseSensitive: Bool = true,
        alreadyStarted: () -> Bool = { false }
    ) -> AccessLease {
        state.withLock { state in
            if let active = state.handles[key], !active.isIdle {
                return AccessLease(handle: active)
            }
            let handle = ScopeHandle(
                url: url,
                engine: engine,
                ledger: ledger,
                access: access,
                isCaseSensitive: isCaseSensitive,
                alreadyStarted: alreadyStarted()
            ) { [weak self] idle in
                self?.remove(idle, for: key)
            }
            state.handles[key] = handle
            return AccessLease(handle: handle)
        }
    }

    /// A lease on the deepest active item that contains `url` and grants `access`, or `nil`
    /// when none does.
    ///
    /// Leasing a covering directory avoids one system start per file, which exhausts the
    /// kernel's sandbox extension table. Items from bookmarks that carry no access, such as
    /// reference bookmarks, never match, and neither do items whose key was detached or whose
    /// start the App Sandbox refused.
    public func lease(covering url: URL, access: AccessMode = .readWrite) -> AccessLease? {
        let target = NormalizedPath(url)
        let candidates = state.withLock { state in
            state.handles.values
                .filter { $0.access.map { $0.satisfies(access) } ?? false && $0.path.contains(target) && $0.coversItsContents }
                .sorted { $0.path.components.count > $1.path.components.count }
        }
        // Leases are made outside the registry's lock, and each candidate is tried exactly
        // once: a lease that ends here may be the item's last, which calls back into the
        // registry to forget the idle item.
        for handle in candidates {
            if let lease = AccessLease(activeHandle: handle) {
                return lease
            }
        }
        return nil
    }

    /// Stops tracking `key`. Existing leases keep their access until they end or
    /// ``endAll()`` is called; new leases resolve again.
    public func detach(_ key: Key) {
        state.withLock { state in
            guard let handle = state.handles.removeValue(forKey: key), !handle.isIdle else { return }
            state.detached[ObjectIdentifier(handle)] = handle
        }
    }

    /// Stops all access immediately, including access held through detached keys. Outstanding
    /// leases become inactive.
    ///
    /// Call this at termination, after anything that reads files, such as watchers, has stopped.
    public func endAll() {
        let all = state.withLock { state in
            defer { state = State() }
            return Array(state.handles.values) + Array(state.detached.values)
        }
        for handle in all {
            handle.invalidate()
        }
    }

    /// The keys with at least one active lease.
    public var activeKeys: Set<Key> {
        state.withLock { Set($0.handles.filter { !$0.value.isIdle }.keys) }
    }

    /// The number of this registry's items whose system start succeeded and is still held,
    /// including items whose key was detached while leased.
    /// ``ScopeLedger/startedScopeCount`` counts the whole process.
    public var startedScopeCount: Int {
        state.withLock { state in
            state.handles.values.count { $0.holdsStartedScope } + state.detached.values.count { $0.holdsStartedScope }
        }
    }

    private func remove(_ handle: ScopeHandle, for key: Key) {
        state.withLock { state in
            if let current = state.handles[key], current === handle, handle.isIdle {
                state.handles[key] = nil
            }
            if handle.isIdle {
                state.detached[ObjectIdentifier(handle)] = nil
            }
        }
    }
}
