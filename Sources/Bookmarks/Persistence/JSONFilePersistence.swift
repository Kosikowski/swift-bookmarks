public import Foundation
import os

/// Stores records in a JSON file with atomic, coordinated writes.
///
/// Before each write, the previous file is kept as `<name>.last-good`. Undecodable files are
/// copied to `<name>.corrupt-<timestamp>` and the last good copy is restored in their place,
/// when ``CorruptionHandling/quarantine`` applies. A last good copy that can't be used
/// either is moved to `<name>.last-good.unusable-<timestamp>` before the records start empty,
/// so a later save doesn't write over it; one that can't be read at all fails the load and
/// leaves every file as it was.
///
/// Records this version can't decode, such as ones written by a newer version, are kept in
/// the file unchanged, and so are fields a newer version added to a record. That holds for
/// the record's own fields, not for what is inside `Metadata`: a field a newer version adds
/// to the metadata is lost when an older version saves the record, unless the metadata type
/// keeps unknown fields itself. A field added to `Metadata` must be optional or have a
/// default when decoding: records written before it existed otherwise can't be read, and
/// are kept in the file but missing from the store. Dates are written in whole seconds.
///
/// Several processes can share the file, such as an app and its extensions through an app
/// group: every change is read, applied and written inside one `NSFileCoordinator` write.
public struct JSONFilePersistence<Key: Hashable & Sendable & Codable, Metadata: Sendable & Codable>: BookmarkPersistence, UnreadableRecordsHolding {
    /// The file holding the records.
    public let fileURL: URL
    /// What happens to an undecodable file.
    public let corruption: CorruptionHandling
    /// Whether the previous file is kept before each write.
    public let keepsLastGoodCopy: Bool

    /// Creates a persistence backed by `fileURL`.
    public init(fileURL: URL, corruption: CorruptionHandling = .quarantine, keepsLastGoodCopy: Bool = true) {
        self.fileURL = fileURL
        self.corruption = corruption
        self.keepsLastGoodCopy = keepsLastGoodCopy
    }

    /// Where the previous version is kept.
    public var lastGoodURL: URL {
        fileURL.deletingLastPathComponent().appending(path: fileURL.lastPathComponent + ".last-good")
    }

    public func load() throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>] {
        let data: Data?
        do {
            data = try Coordination.read(at: fileURL, options: []) { url in try Self.contents(of: url) }
        } catch {
            throw PersistenceError(.readFailed, underlying: error as NSError)
        }
        guard let data else { return [] }
        do {
            return try PersistedEnvelope<Key, Metadata>.decode(data).records
        } catch where error.reason == .unreadable && corruption == .quarantine {
            return try repair()
        }
    }

    public func save(_ records: [BookmarkRecord<Key, Metadata>]) throws(PersistenceError) {
        try update { _ in records }
    }

    /// Reads, transforms and writes the file inside one coordinated write, so another process
    /// coordinating on the same file can't write in between.
    public func update(
        _ transform: ([BookmarkRecord<Key, Metadata>]) -> [BookmarkRecord<Key, Metadata>]?
    ) throws(PersistenceError) {
        do {
            try Coordination.write(at: fileURL, options: .forMerging) { url in
                let stored = try storedRepairing(at: url)
                guard let records = transform(stored.records) else { return }
                let encoded = try PersistedEnvelope<Key, Metadata>.encode(records, over: stored, pretty: true)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if keepsLastGoodCopy {
                    keepLastGoodCopy(of: url)
                }
                try encoded.write(to: url, options: .atomic)
            }
        } catch let error as PersistenceError {
            throw error
        } catch {
            throw PersistenceError(.writeFailed, underlying: error as NSError)
        }
    }

    private static func contents(of url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try Data(contentsOf: url)
    }

    /// Quarantines an unreadable file inside a coordinated write, so the recovered records
    /// are what the file holds afterwards.
    /// Whether the file holds records this version can't read, such as ones a newer version
    /// wrote. They aren't among the records ``load()`` returns.
    func holdsUnreadableRecords() throws(PersistenceError) -> Bool {
        let data: Data?
        do {
            data = try Coordination.read(at: fileURL, options: []) { url in try Self.contents(of: url) }
        } catch {
            throw PersistenceError(.readFailed, underlying: error as NSError)
        }
        guard let data, let stored = try? PersistedEnvelope<Key, Metadata>.decode(data) else { return false }
        return !stored.preserved.isEmpty
    }

    private func repair() throws(PersistenceError) -> [BookmarkRecord<Key, Metadata>] {
        do {
            return try Coordination.write(at: fileURL, options: .forMerging) { url in
                try storedRepairing(at: url).records
            }
        } catch let error as PersistenceError {
            throw error
        } catch {
            throw PersistenceError(.writeFailed, underlying: error as NSError)
        }
    }

    /// The records in the file at `url`, which must be coordinated for writing.
    ///
    /// An unreadable file is copied aside when ``CorruptionHandling/quarantine`` applies, then
    /// replaced with the last good copy, or removed when there is none. Nothing replaces the
    /// file until its copy exists, so a failure throws and leaves the unreadable bytes in place.
    private func storedRepairing(at url: URL) throws(PersistenceError) -> StoredRecords<Key, Metadata> {
        let data: Data?
        do {
            data = try Self.contents(of: url)
        } catch {
            throw PersistenceError(.readFailed, underlying: error as NSError)
        }
        guard let data else { return StoredRecords() }
        do {
            return try PersistedEnvelope<Key, Metadata>.decode(data)
        } catch where error.reason == .unreadable && corruption == .quarantine {
            Log.persistence.error("Stored bookmarks in \(url.lastPathComponent, privacy: .private) are unreadable; moving them aside")
            // Read before anything is moved, so a copy that can't be read now is still there,
            // along with the unreadable file, when the load is tried again.
            let lastGood = try lastGood()
            do {
                try FileManager.default.copyItem(at: url, to: quarantineURL(for: url))
                if let lastGood {
                    try lastGood.data.write(to: url, options: .atomic)
                    return lastGood.stored
                }
                try FileManager.default.removeItem(at: url)
                return StoredRecords()
            } catch {
                throw PersistenceError(.writeFailed, underlying: error as NSError)
            }
        }
    }

    /// Copies the file at `url` to ``lastGoodURL`` before it's replaced.
    ///
    /// The copy is a safety net, so failing to make it doesn't fail the save. It's written
    /// atomically, so a failure leaves the previous copy whole.
    private func keepLastGoodCopy(of url: URL) {
        do {
            guard let current = try Self.contents(of: url) else { return }
            try current.write(to: lastGoodURL, options: .atomic)
        } catch {
            Log.persistence.error("Keeping the last good copy of \(url.lastPathComponent, privacy: .private) failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// A name for the quarantined copy of `url` that no earlier quarantine used.
    private func quarantineURL(for url: URL, marking mark: String = "corrupt") -> URL {
        let folder = url.deletingLastPathComponent()
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        var candidate = folder.appending(path: "\(url.lastPathComponent).\(mark)-\(stamp)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(url.lastPathComponent).\(mark)-\(stamp)-\(suffix)")
            suffix += 1
        }
        return candidate
    }

    /// The last good copy, when one is kept and holds records this version reads.
    ///
    /// A copy that can't be read from disk throws, since it may be readable next time. One
    /// whose bytes this version can't use, such as one a newer version wrote, is moved aside
    /// so the next save doesn't replace it, and counts as none.
    private func lastGood() throws(PersistenceError) -> (data: Data, stored: StoredRecords<Key, Metadata>)? {
        guard keepsLastGoodCopy else { return nil }
        let data: Data?
        do {
            data = try Self.contents(of: lastGoodURL)
        } catch {
            throw PersistenceError(.readFailed, underlying: error as NSError)
        }
        guard let data else { return nil }
        do {
            return (data, try PersistedEnvelope<Key, Metadata>.decode(data))
        } catch {
            Log.persistence.error("The last good copy of \(fileURL.lastPathComponent, privacy: .private) can't be used either, so the records start empty: \(String(describing: error), privacy: .private)")
            do {
                try FileManager.default.moveItem(at: lastGoodURL, to: quarantineURL(for: lastGoodURL, marking: "unusable"))
            } catch {
                throw PersistenceError(.writeFailed, underlying: error as NSError)
            }
            return nil
        }
    }
}

extension JSONFilePersistence {
    /// A stream that yields each time the file is created or changed through a coordinated
    /// write, such as a save by another process sharing it.
    ///
    /// Saves by this process are reported too; reloading after them finds nothing new. Pass
    /// the stream to ``BookmarkStore/reload(on:)`` to keep a store current. The stream ends
    /// when its consumer stops iterating. Observing creates the file's folder if it's missing.
    public func changes() -> AsyncStream<Void> {
        let folder = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            // Without the folder, changes aren't reported until something creates it.
            Log.persistence.error("Creating the folder of \(fileURL.lastPathComponent, privacy: .private) to observe it failed: \(String(describing: error), privacy: .private)")
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let presenter = FilePresenter(folder: folder, file: fileURL) { continuation.yield() }
            NSFileCoordinator.addFilePresenter(presenter)
            continuation.onTermination = { _ in NSFileCoordinator.removeFilePresenter(presenter) }
        }
    }
}

/// Presents the file's folder, because presenters of a file aren't told when it's created.
// Unchecked because NSFilePresenter requires an NSObject; every property is immutable, and
// the system calls it on its own serial queue.
private final class FilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let file: NormalizedPath
    private let onChange: @Sendable () -> Void

    init(folder: URL, file: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = folder
        presentedItemOperationQueue = OperationQueue()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        self.file = NormalizedPath(file.resolvingSymlinksInPath())
        self.onChange = onChange
    }

    func presentedSubitemDidChange(at url: URL) {
        if file.matches(NormalizedPath(url.resolvingSymlinksInPath())) {
            onChange()
        }
    }
}
