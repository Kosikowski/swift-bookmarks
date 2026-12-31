import Foundation

/// A persistence that can hold records it doesn't return from `load()`, because this version
/// can't read them.
protocol UnreadableRecordsHolding {
    func holdsUnreadableRecords() throws(PersistenceError) -> Bool
}

/// Records whether a one-time migration has run.
public struct MigrationMarker: Sendable {
    private let isCompleteCheck: @Sendable () -> Bool
    private let markCompleteAction: @Sendable () -> Void

    /// Creates a marker from closures that read and set the completion flag.
    ///
    /// To rely on the clean-up alone, report completion when the legacy data is gone and do
    /// nothing in `markComplete`.
    public init(isComplete: @escaping @Sendable () -> Bool, markComplete: @escaping @Sendable () -> Void) {
        isCompleteCheck = isComplete
        markCompleteAction = markComplete
    }

    /// Keeps the completion flag as a Boolean in `UserDefaults`.
    ///
    /// The standard defaults belong to one app or extension. When several processes share the
    /// base persistence, such as through an app group, pass the group's `suiteName`, so the
    /// migration that one of them ran counts for all of them.
    public static func userDefaults(key: String, suiteName: String? = nil) -> MigrationMarker {
        MigrationMarker(
            isComplete: { defaults(suiteName)?.bool(forKey: key) ?? false },
            markComplete: { defaults(suiteName)?.set(true, forKey: key) }
        )
    }

    /// Whether the migration has run.
    public var isComplete: Bool { isCompleteCheck() }

    /// Records that the migration has run.
    public func markComplete() { markCompleteAction() }

    private static func defaults(_ suiteName: String?) -> UserDefaults? {
        guard let suiteName else { return .standard }
        return UserDefaults(suiteName: suiteName)
    }
}

/// Imports records from a legacy source once, the first time the base persistence is empty.
///
/// The legacy data is cleaned up only after the imported records were saved, so a failed
/// import never loses the original. When the base already holds records, the legacy data is
/// superseded and cleaned up without being read. The marker keeps a store the user later empties from
/// being filled again from legacy data.
///
/// While a built-in base holds records only a newer version of the app can read, nothing is
/// imported and nothing is cleaned up: the import could replace them, and they supersede
/// the legacy data once this version can read them.
public struct MigratingPersistence<Base: BookmarkPersistence>: BookmarkPersistence {
    public typealias Key = Base.Key
    public typealias Metadata = Base.Metadata

    private let base: Base
    private let marker: MigrationMarker
    private let legacy: @Sendable () throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>]?
    private let cleanUp: @Sendable () -> Void

    /// Creates a migrating persistence.
    ///
    /// - Parameters:
    ///   - base: Where records live from now on.
    ///   - marker: Records that the migration ran. A failed legacy read leaves it unset.
    ///   - legacy: Reads records from the old location, or returns `nil` when there are none.
    ///   - cleanUp: Removes the old data. Runs once, after the imported records are saved or
    ///     when the base already holds records.
    public init(
        base: Base,
        marker: MigrationMarker,
        legacy: @escaping @Sendable () throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>]?,
        cleanUp: @escaping @Sendable () -> Void = {}
    ) {
        self.base = base
        self.marker = marker
        self.legacy = legacy
        self.cleanUp = cleanUp
    }

    public func load() throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>] {
        let current = try base.load()
        guard !marker.isComplete else { return current }
        guard current.isEmpty else {
            // The base already holds records, such as from an import whose clean-up didn't
            // run, so the legacy data is superseded.
            cleanUp()
            marker.markComplete()
            return current
        }
        // Records a newer version wrote aren't among `current`, and an import with one of
        // their keys would replace them.
        if let holder = base as? any UnreadableRecordsHolding, try holder.holdsUnreadableRecords() {
            return current
        }
        guard let imported = try legacy(), !imported.isEmpty else {
            marker.markComplete()
            return current
        }
        // Another process sharing the base may have saved records since they were read; those
        // supersede the import, the same as records found at the start.
        var result = imported
        try base.update { stored in
            guard stored.isEmpty else {
                result = stored
                return nil
            }
            return imported
        }
        cleanUp()
        marker.markComplete()
        return result
    }

    public func save(_ records: [BookmarkRecord<Key, Metadata>]) throws(PersistenceError) {
        try base.save(records)
    }

    public var storesRecordState: Bool { base.storesRecordState }

    public func update(
        _ transform: ([BookmarkRecord<Key, Metadata>]) -> [BookmarkRecord<Key, Metadata>]?
    ) throws(PersistenceError) {
        if !marker.isComplete {
            _ = try load()
        }
        try base.update(transform)
    }
}
