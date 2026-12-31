@testable import Bookmarks
import BookmarksTesting
import Foundation
import Synchronization
import Testing

/// What is read back from storage must be what was saved, and nothing that could still be
/// recovered may be written over.
private struct TemporaryFolder {
    let directory = FileManager.default.temporaryDirectory.appending(path: "swift-bookmarks-fidelity-\(UUID().uuidString)")
    var fileURL: URL { directory.appending(path: "bookmarks.json") }

    func persistence<Metadata: Sendable & Codable>(_: Metadata.Type = Tag.self) -> JSONFilePersistence<String, Metadata> {
        JSONFilePersistence(fileURL: fileURL)
    }

    func write(_ text: String, to url: URL? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url ?? fileURL)
    }

    func files() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))?.sorted() ?? []
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private func record(_ key: String, kind: BookmarkKind = .appScoped(.readWrite)) -> TestRecord {
    TestRecord(
        key: key,
        data: BookmarkData(Data(key.utf8)),
        kind: kind,
        lastKnownPath: "/Users/me/\(key)",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        metadata: Tag(name: key)
    )
}

/// A clock that is never on a whole second, as the system's isn't.
private let fractionalClock: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_700_000_000.75) }

@Suite("Record dates")
struct RecordDateTests {
    @Test func theStoreKeepsWholeSeconds() async throws {
        let engine = Fixtures.engine()
        let store = TestStore(persistence: InMemoryPersistence(), policy: StorePolicy(recordsLastUse: true), service: Fixtures.service(engine), now: fractionalClock)
        engine.addItem(at: "/Users/me/A")

        let added = try await store.add(engine.grant("/Users/me/A", origin: .openPanel), key: "a", metadata: Tag(name: "a"))
        try await store.lease("a").end()
        engine.removeItem(at: "/Users/me/A")
        _ = try? await store.lease("a")
        let record = try #require(try await store.record("a"))

        let whole = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(added.createdAt == whole)
        #expect(record.lastUsedAt == whole)
        #expect(record.status == .unavailable(.missing, since: whole))
    }

    @Test func aRecordReadBackFromAFileEqualsTheOneSaved() async throws {
        let folder = TemporaryFolder()
        defer { folder.remove() }
        let engine = Fixtures.engine()
        let store = TestStore(persistence: folder.persistence(), service: Fixtures.service(engine), now: fractionalClock)
        engine.addItem(at: "/Users/me/A")

        let added = try await store.add(engine.grant("/Users/me/A", origin: .openPanel), key: "a", metadata: Tag(name: "a"))

        let reopened = TestStore(persistence: folder.persistence(), service: Fixtures.service(engine))
        #expect(try await reopened.records() == [added])
    }

    /// Dates that lost their fraction in storage made every untouched record look changed.
    @Test(.timeLimit(.minutes(1)))
    func aChangeReportsOnlyTheRecordItChanged() async throws {
        let folder = TemporaryFolder()
        defer { folder.remove() }
        let engine = Fixtures.engine()
        let store = TestStore(persistence: folder.persistence(), service: Fixtures.service(engine), now: fractionalClock)
        for key in ["a", "b"] {
            engine.addItem(at: "/Users/me/\(key)")
            try await store.add(engine.grant("/Users/me/\(key)", origin: .openPanel), key: key, metadata: Tag(name: key))
        }
        let changes = try await store.updates()

        try await store.updateMetadata("b") { $0.name = "renamed" }
        try await store.reload()
        try await store.forget("b")

        #expect(await collect(changes, count: 2) == ["updated b", "removed b"])
    }

    @Test func userDefaultsRoundTripsTheStoresDates() async throws {
        let suiteName = "swift-bookmarks.tests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let engine = Fixtures.engine()
        let persistence = UserDefaultsPersistence<String, Tag>(key: "bookmarks", suiteName: suiteName)
        let store = TestStore(persistence: persistence, service: Fixtures.service(engine), now: fractionalClock)
        engine.addItem(at: "/Users/me/A")

        let added = try await store.add(engine.grant("/Users/me/A", origin: .openPanel), key: "a", metadata: Tag(name: "a"))

        #expect(try persistence.load() == [added])
    }

    @Test func aCopiedRecordsDatesLoseTheirFraction() async throws {
        let engine = Fixtures.engine()
        let store = TestStore(persistence: InMemoryPersistence(), service: Fixtures.service(engine), now: fractionalClock)
        var source = record("a")
        source.lastUsedAt = Date(timeIntervalSince1970: 1_700_000_050.5)
        source.status = .unavailable(.missing, since: Date(timeIntervalSince1970: 1_700_000_060.9))

        let copy = try await store.add(copyOf: source, key: "copy", metadata: Tag(name: "copy"))

        #expect(copy.lastUsedAt == Date(timeIntervalSince1970: 1_700_000_050))
        #expect(copy.status == .unavailable(.missing, since: Date(timeIntervalSince1970: 1_700_000_060)))
    }

    @Test(arguments: [
        (1_700_000_000.0, 1_700_000_000.0),
        (1_700_000_000.999, 1_700_000_000.0),
        (0.25, 0.0),
        (-0.25, -1.0),
        (-978_307_200.5, -978_307_201.0),
    ])
    func roundingDownNeverMovesADateForwards(_ interval: TimeInterval, _ expected: TimeInterval) {
        #expect(Date(timeIntervalSince1970: interval).roundedDownToWholeSeconds == Date(timeIntervalSince1970: expected))
    }

    @Test func statusesWithoutADateAreUnchanged() {
        #expect(RecordStatus.available.withWholeSecondDates == .available)
        #expect(RecordStatus.unknown.withWholeSecondDates == .unknown)
    }

    @Test func wholeSecondDatesSurviveTheJSONFormat() throws {
        let stamped = record("a")

        let decoded = try PersistedEnvelope<String, Tag>.decode(PersistedEnvelope<String, Tag>.encode([stamped], pretty: false))

        #expect(decoded.records == [stamped])
    }
}

@Suite("JSONFilePersistence: an unusable last good copy")
struct UnusableLastGoodCopyTests {
    private let folder = TemporaryFolder()
    static let newer = #"{"schemaVersion": 9, "records": [{"key": "from-the-future"}]}"#

    func unusable() -> [String] {
        folder.files().filter { $0.hasPrefix("bookmarks.json.last-good.unusable-") }
    }

    func contents(_ name: String) throws -> String {
        try String(contentsOf: folder.directory.appending(path: name), encoding: .utf8)
    }

    @Test func aCopyFromANewerVersionIsMovedAsideNotWrittenOver() throws {
        defer { folder.remove() }
        let persistence = folder.persistence()
        try folder.write("garbage")
        try folder.write(Self.newer, to: persistence.lastGoodURL)

        #expect(try persistence.load().isEmpty)
        // Two saves: the second keeps the first as the last good copy.
        try persistence.save([record("a")])
        try persistence.save([record("a"), record("b")])

        let kept = try #require(unusable().first)
        #expect(unusable().count == 1)
        #expect(try contents(kept) == Self.newer)
        #expect(try persistence.load().map(\.key) == ["a", "b"])
    }

    @Test func aGarbageCopyIsMovedAsideToo() throws {
        defer { folder.remove() }
        let persistence = folder.persistence()
        try folder.write("garbage")
        try folder.write("more garbage", to: persistence.lastGoodURL)

        #expect(try persistence.load().isEmpty)

        let kept = try #require(unusable().first)
        #expect(try contents(kept) == "more garbage")
        #expect(!folder.files().contains("bookmarks.json.last-good"))
        #expect(folder.files().count { $0.hasPrefix("bookmarks.json.corrupt-") } == 1)
    }

    @Test(.disabled(if: getuid() == 0, "File permissions don't restrict root"))
    func aCopyThatCantBeReadFailsTheLoadAndMovesNothing() throws {
        let persistence = folder.persistence()
        let lastGoodPath = persistence.lastGoodURL.path(percentEncoded: false)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lastGoodPath)
            folder.remove()
        }
        try persistence.save([record("a")])
        try persistence.save([record("a"), record("b")])
        try folder.write("garbage")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lastGoodPath)

        let loadError = #expect(throws: PersistenceError.self) { try persistence.load() }
        let saveError = #expect(throws: PersistenceError.self) { try persistence.save([]) }

        #expect(loadError?.reason == .readFailed)
        #expect(saveError?.reason == .readFailed)
        #expect(folder.files() == ["bookmarks.json", "bookmarks.json.last-good"])
        #expect(try contents("bookmarks.json") == "garbage")

        // Once the copy can be read again, it's recovered.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lastGoodPath)
        #expect(try persistence.load().map(\.key) == ["a"])
    }

    @Test func aMissingCopyStillStartsEmpty() throws {
        defer { folder.remove() }
        try folder.write("garbage")

        #expect(try folder.persistence().load().isEmpty)
        #expect(unusable().isEmpty)
    }

    @Test func aCopyThatIsNotKeptIsLeftAlone() throws {
        defer { folder.remove() }
        let persistence = JSONFilePersistence<String, Tag>(fileURL: folder.fileURL, keepsLastGoodCopy: false)
        try folder.write("garbage")
        try folder.write(Self.newer, to: persistence.lastGoodURL)

        #expect(try persistence.load().isEmpty)

        #expect(try contents("bookmarks.json.last-good") == Self.newer)
        #expect(unusable().isEmpty)
    }

    @Test func everyUnusableCopyKeepsItsOwnName() throws {
        defer { folder.remove() }
        let persistence = folder.persistence()
        for round in ["first", "second"] {
            try folder.write("garbage")
            try folder.write(round, to: persistence.lastGoodURL)
            #expect(try persistence.load().isEmpty)
        }

        #expect(unusable().count == 2)
        #expect(Set(try unusable().map(contents)) == ["first", "second"])
    }
}

@Suite("Fields this version doesn't know")
struct UnknownFieldTests {
    struct Old: Codable, Sendable, Equatable {
        var name: String
    }

    struct WithOptional: Codable, Sendable, Equatable {
        var name: String
        var color: String?
    }

    struct WithRequired: Codable, Sendable, Equatable {
        var name: String
        var color: String
    }

    private let folder = TemporaryFolder()

    func record<Metadata>(_ metadata: Metadata) -> BookmarkRecord<String, Metadata> {
        BookmarkRecord(
            key: "a",
            data: BookmarkData(Data([1])),
            kind: .appScoped(.readWrite),
            lastKnownPath: "/Users/me/A",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            metadata: metadata
        )
    }

    /// Documented on `JSONFilePersistence`: only the record's own fields are kept.
    @Test func aFieldANewerVersionAddedInsideTheMetadataIsLostWhenAnOlderOneSaves() throws {
        defer { folder.remove() }
        try folder.persistence(WithOptional.self).save([record(WithOptional(name: "A", color: "red"))])

        let old = folder.persistence(Old.self)
        var records = try old.load()
        records[0].metadata.name = "renamed"
        try old.save(records)

        #expect(try folder.persistence(WithOptional.self).load().first?.metadata == WithOptional(name: "renamed", color: nil))
    }

    @Test func anOptionalFieldAddedToTheMetadataReadsOlderRecords() throws {
        defer { folder.remove() }
        try folder.persistence(Old.self).save([record(Old(name: "A"))])

        #expect(try folder.persistence(WithOptional.self).load().first?.metadata == WithOptional(name: "A", color: nil))
    }

    /// Documented on `JSONFilePersistence`: such records are kept in the file but not loaded.
    @Test func aRequiredFieldAddedToTheMetadataHidesOlderRecordsWithoutLosingThem() throws {
        defer { folder.remove() }
        try folder.persistence(Old.self).save([record(Old(name: "A"))])
        let newer = folder.persistence(WithRequired.self)

        #expect(try newer.load().isEmpty)
        #expect(try newer.holdsUnreadableRecords())
        try newer.update { $0 }

        #expect(try folder.persistence(Old.self).load() == [record(Old(name: "A"))])
    }
}

@Suite("MigratingPersistence: records only a newer version reads")
struct MigrationOverUnreadableRecordsTests {
    final class Counter: Sendable {
        private let count = Mutex(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        var marker: MigrationMarker { MigrationMarker(isComplete: { self.isSet }, markComplete: { self.value.withLock { $0 = true } }) }
    }

    private let folder = TemporaryFolder()

    /// A file whose only record has a kind this version doesn't know, under the key the
    /// legacy data also uses.
    func writeNewerRecord() throws -> String {
        try folder.persistence().save([record("a", kind: .reference)])
        let text = try String(contentsOf: folder.fileURL, encoding: .utf8)
            .replacingOccurrences(of: #""kind" : "reference""#, with: #""kind" : "futureKind""#)
        #expect(text.contains("futureKind"))
        try folder.write(text)
        return text
    }

    @Test func nothingIsImportedOverThem() throws {
        defer { folder.remove() }
        let newer = try writeNewerRecord()
        let cleanUps = Counter()
        let legacyReads = Counter()
        let flag = Flag()
        let migrating = MigratingPersistence(
            base: folder.persistence(),
            marker: flag.marker,
            legacy: {
                legacyReads.increment()
                return [record("a")]
            },
            cleanUp: { cleanUps.increment() }
        )

        #expect(try migrating.load().isEmpty)

        #expect(try String(contentsOf: folder.fileURL, encoding: .utf8) == newer)
        #expect(legacyReads.value == 0)
        #expect(cleanUps.value == 0, "the legacy data is still the only copy this version can read")
        #expect(!flag.isSet)
    }

    @Test func aChangeKeepsThemToo() throws {
        defer { folder.remove() }
        _ = try writeNewerRecord()
        let migrating = MigratingPersistence(base: folder.persistence(), marker: Flag().marker, legacy: { [record("a")] })

        try migrating.update { $0 + [record("b")] }

        let text = try String(contentsOf: folder.fileURL, encoding: .utf8)
        #expect(text.contains("futureKind"))
        #expect(try folder.persistence().load().map(\.key) == ["b"])
    }

    @Test func userDefaultsBasesAreProtectedTheSameWay() throws {
        let suiteName = "swift-bookmarks.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let base = UserDefaultsPersistence<String, Tag>(key: "bookmarks", suiteName: suiteName)
        try base.save([record("a", kind: .reference)])
        let saved = try #require(defaults.data(forKey: "bookmarks"))
        let text = String(decoding: saved, as: UTF8.self)
        let newer = Data(text.replacingOccurrences(of: #""kind":"reference""#, with: #""kind":"futureKind""#).utf8)
        defaults.set(newer, forKey: "bookmarks")
        let flag = Flag()
        let migrating = MigratingPersistence(base: base, marker: flag.marker, legacy: { [record("a")] })

        #expect(try base.holdsUnreadableRecords())
        #expect(try migrating.load().isEmpty)

        #expect(defaults.data(forKey: "bookmarks") == newer)
        #expect(!flag.isSet)
    }

    @Test func anEmptyBaseStillImports() throws {
        defer { folder.remove() }
        let flag = Flag()
        let migrating = MigratingPersistence(base: folder.persistence(), marker: flag.marker, legacy: { [record("a")] })

        #expect(try !folder.persistence().holdsUnreadableRecords())
        #expect(try migrating.load() == [record("a")])
        #expect(flag.isSet)
    }

    @Test func aBaseThatCantTellStillImports() throws {
        let base = InMemoryPersistence<String, Tag>()
        let migrating = MigratingPersistence(base: base, marker: Flag().marker, legacy: { [record("a")] })

        #expect(try migrating.load() == [record("a")])
    }

    @Test func readableRecordsBesideUnreadableOnesStillSupersedeTheLegacyData() throws {
        defer { folder.remove() }
        _ = try writeNewerRecord()
        try folder.persistence().update { $0 + [record("b")] }
        let cleanUps = Counter()
        let flag = Flag()
        let migrating = MigratingPersistence(base: folder.persistence(), marker: flag.marker, legacy: { [record("a")] }, cleanUp: { cleanUps.increment() })

        #expect(try migrating.load().map(\.key) == ["b"])
        #expect(cleanUps.value == 1)
        #expect(flag.isSet)
    }

    @Test func aCorruptFileHoldsNoUnreadableRecords() throws {
        defer { folder.remove() }
        try folder.write("garbage")

        #expect(try !folder.persistence().holdsUnreadableRecords())
    }
}
