import Foundation
import os

/// Stores records as JSON under one `UserDefaults` key.
///
/// Suitable for a handful of bookmarks written by one process. Undecodable data is moved to
/// `<key>.corrupted`, replacing any earlier undecodable value, when
/// ``CorruptionHandling/quarantine`` applies; records this version
/// can't decode are kept unchanged. `UserDefaults` offers no way to read and write as one
/// step, so use ``JSONFilePersistence`` for records that several processes change.
///
/// What ``JSONFilePersistence`` says about fields added to `Metadata` and about dates applies
/// here too.
///
/// On iOS, iPadOS and visionOS, an app launched in the background before the device is first
/// unlocked finds its defaults empty. Loading and saving then fail with
/// ``PersistenceError/Reason/readFailed`` instead of reading as "no records", so a store
/// doesn't start empty and replace the stored records with its next change; it loads again
/// the next time it's used. ``ProtectedDataAvailability`` decides, and can be replaced.
public struct UserDefaultsPersistence<Key: Hashable & Sendable & Codable, Metadata: Sendable & Codable>: BookmarkPersistence, UnreadableRecordsHolding {
    /// The defaults key holding the records.
    public let key: String
    /// The defaults suite, or `nil` for the standard defaults.
    public let suiteName: String?
    /// What happens to undecodable data.
    public let corruption: CorruptionHandling
    /// Whether the defaults can be read now, or are still locked since the device started.
    public let protectedData: ProtectedDataAvailability

    /// Creates a persistence for `key` in the given suite.
    ///
    /// - Parameter protectedData: Whether the defaults can be read now. The default asks the
    ///   system; see ``ProtectedDataAvailability/system``.
    public init(
        key: String,
        suiteName: String? = nil,
        corruption: CorruptionHandling = .quarantine,
        protectedData: ProtectedDataAvailability = .system
    ) {
        self.key = key
        self.suiteName = suiteName
        self.corruption = corruption
        self.protectedData = protectedData
    }

    /// The key that receives undecodable data.
    public var quarantineKey: String { key + ".corrupted" }

    public func load() throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>] {
        try stored(in: defaults()).records
    }

    public func save(_ records: [BookmarkRecord<Key, Metadata>]) throws(PersistenceError) {
        try update { _ in records }
    }

    public func update(
        _ transform: ([BookmarkRecord<Key, Metadata>]) -> [BookmarkRecord<Key, Metadata>]?
    ) throws(PersistenceError) {
        let defaults = try defaults()
        let stored = try stored(in: defaults)
        guard let records = transform(stored.records) else { return }
        let data = try PersistedEnvelope<Key, Metadata>.encode(records, over: stored, pretty: false)
        defaults.set(data, forKey: key)
    }

    /// Whether the stored data holds records this version can't read, such as ones a newer
    /// version wrote. They aren't among the records ``load()`` returns.
    func holdsUnreadableRecords() throws(PersistenceError) -> Bool {
        guard let data = try defaults().data(forKey: key), let stored = try? PersistedEnvelope<Key, Metadata>.decode(data) else {
            return false
        }
        return !stored.preserved.isEmpty
    }

    private func stored(in defaults: UserDefaults) throws(PersistenceError) -> StoredRecords<Key, Metadata> {
        guard let data = defaults.data(forKey: key) else {
            if defaults.object(forKey: key) != nil {
                return try handleCorruption(of: nil, in: defaults, error: PersistenceError(.unreadable))
            }
            return StoredRecords()
        }
        do {
            return try PersistedEnvelope<Key, Metadata>.decode(data)
        } catch where error.reason == .unreadable {
            return try handleCorruption(of: data, in: defaults, error: error)
        }
    }

    private func defaults() throws(PersistenceError) -> UserDefaults {
        // Locked defaults read as empty, which must not pass for "nothing stored".
        guard protectedData.isAvailable else {
            Log.persistence.error("Stored bookmarks can't be read until the device is unlocked for the first time")
            throw PersistenceError(.readFailed, underlying: CocoaError(.fileReadNoPermission) as NSError)
        }
        guard let suiteName else { return .standard }
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw PersistenceError(.readFailed)
        }
        return defaults
    }

    private func handleCorruption(
        of data: Data?,
        in defaults: UserDefaults,
        error: PersistenceError
    ) throws(PersistenceError) -> StoredRecords<Key, Metadata> {
        guard corruption == .quarantine else { throw error }
        Log.persistence.error("Stored bookmarks under \(key, privacy: .private) are unreadable; moving them aside")
        defaults.set(data ?? defaults.object(forKey: key), forKey: quarantineKey)
        defaults.removeObject(forKey: key)
        return StoredRecords()
    }
}
