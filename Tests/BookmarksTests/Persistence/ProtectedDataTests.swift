@testable import Bookmarks
import BookmarksTesting
import Foundation
import Synchronization
import Testing

/// Before the device is first unlocked, `UserDefaults` read as empty. That must fail loading,
/// not pass for "no records": a store that started empty would replace what is stored.
@Suite("UserDefaultsPersistence: defaults locked until first unlock")
struct LockedDefaultsTests {
    final class Lock: Sendable {
        private let locked = Mutex(true)
        var availability: ProtectedDataAvailability { ProtectedDataAvailability { [self] in !locked.withLock { $0 } } }
        func unlock() { locked.withLock { $0 = false } }
        func lock() { locked.withLock { $0 = true } }
    }

    let suiteName = "swift-bookmarks.tests.\(UUID().uuidString)"
    let lock = Lock()
    var defaults: UserDefaults { UserDefaults(suiteName: suiteName)! }

    func persistence(_ availability: ProtectedDataAvailability? = nil) -> UserDefaultsPersistence<String, Tag> {
        UserDefaultsPersistence(key: "bookmarks", suiteName: suiteName, protectedData: availability ?? lock.availability)
    }

    func record(_ key: String) -> TestRecord {
        TestRecord(
            key: key,
            data: BookmarkData(Data(key.utf8)),
            kind: .appScoped(.readWrite),
            lastKnownPath: "/Users/me/\(key)",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            metadata: Tag(name: key)
        )
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func loadingFailsInsteadOfReadingAsEmpty() throws {
        defer { cleanUp() }
        try persistence(.always).save([record("a")])

        let error = #expect(throws: PersistenceError.self) { try persistence().load() }

        #expect(error?.reason == .readFailed)
        lock.unlock()
        #expect(try persistence().load() == [record("a")])
    }

    @Test func savingFailsAndLeavesWhatIsStored() throws {
        defer { cleanUp() }
        try persistence(.always).save([record("a")])
        let before = defaults.data(forKey: "bookmarks")

        let saveError = #expect(throws: PersistenceError.self) { try persistence().save([record("b")]) }
        let updateError = #expect(throws: PersistenceError.self) { try persistence().update { $0 + [record("b")] } }

        #expect(saveError?.reason == .readFailed)
        #expect(updateError?.reason == .readFailed)
        #expect(defaults.data(forKey: "bookmarks") == before)
    }

    @Test func theTransformIsNeverCalledWhileLocked() {
        defer { cleanUp() }
        let called = Mutex(false)

        #expect(throws: PersistenceError.self) {
            try persistence().update { records in
                called.withLock { $0 = true }
                return records
            }
        }

        #expect(!called.withLock { $0 })
    }

    @Test func nothingIsQuarantinedWhileLocked() throws {
        defer { cleanUp() }
        defaults.set("not bookmark data", forKey: "bookmarks")

        #expect(throws: PersistenceError.self) { try persistence().load() }

        #expect(defaults.string(forKey: "bookmarks") == "not bookmark data")
        #expect(defaults.object(forKey: persistence().quarantineKey) == nil)
    }

    /// The scenario end to end: a background launch before first unlock, a change, then the
    /// user unlocks.
    @Test func aStoreKeepsItsRecordsAcrossALaunchBeforeFirstUnlock() async throws {
        defer { cleanUp() }
        try persistence(.always).save([record("a")])
        let engine = Fixtures.engine()
        engine.addItem(at: "/Users/me/New")
        let store = TestStore(persistence: persistence(), service: Fixtures.service(engine))

        let loadError = await #expect(throws: TestStore.Failure.self) { try await store.records() }
        let addError = await #expect(throws: TestStore.Failure.self) {
            try await store.add(engine.grant("/Users/me/New", origin: .openPanel), key: "new", metadata: Tag(name: "new"))
        }

        guard case .persistence(let failure) = loadError, case .persistence = addError else {
            Issue.record("Expected persistence errors, got \(String(describing: loadError)) and \(String(describing: addError))")
            return
        }
        #expect(failure.reason == .readFailed)
        #expect(!store.snapshot.isLoaded)
        #expect(try persistence(.always).load() == [record("a")], "nothing was written while locked")
        #expect(engine.isBalanced, "\(engine.balanceReport)")

        lock.unlock()
        try await store.add(engine.grant("/Users/me/New", origin: .openPanel), key: "new", metadata: Tag(name: "new"))

        #expect(try await store.keys() == ["a", "new"])
        #expect(try persistence(.always).load().map(\.key) == ["a", "new"])
    }

    @Test func aMigrationOverLockedDefaultsImportsNothing() throws {
        defer { cleanUp() }
        let completed = Mutex(false)
        let marker = MigrationMarker(isComplete: { completed.withLock { $0 } }, markComplete: { completed.withLock { $0 = true } })
        let migrating = MigratingPersistence(base: persistence(), marker: marker, legacy: { [record("legacy")] })

        #expect(throws: PersistenceError.self) { try migrating.load() }
        #expect(!completed.withLock { $0 })

        lock.unlock()
        #expect(try migrating.load() == [record("legacy")])
    }

    @Test func lockingAgainFailsAgain() throws {
        defer { cleanUp() }
        lock.unlock()
        try persistence().save([record("a")])

        lock.lock()

        #expect(throws: PersistenceError.self) { try persistence().load() }
    }

    @Test func theSystemsAnswerLetsTheTestsReadAndWrite() throws {
        defer { cleanUp() }
        let persistence = UserDefaultsPersistence<String, Tag>(key: "bookmarks", suiteName: suiteName)

        try persistence.save([record("a")])

        #expect(ProtectedDataAvailability.system.isAvailable)
        #expect(ProtectedDataAvailability.always.isAvailable)
        #expect(try persistence.load() == [record("a")])
    }
}

/// The file the system's answer is read from: only a marker that exists and that the system
/// refuses to read means "locked". Every other outcome must let a store load.
@Suite("ProtectedDataAvailability: the marker file")
struct ProtectedDataProbeTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "swift-bookmarks-probe-\(UUID().uuidString)")
    var marker: URL { folder.appending(path: "nested/protected-data-probe") }

    func cleanUp() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path(percentEncoded: false))
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aMissingMarkerIsMadeAndCountsAsAvailable() {
        defer { cleanUp() }

        #expect(ProtectedDataAvailability.probe(marker: marker))

        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        #expect(ProtectedDataAvailability.probe(marker: marker), "and reads fine the next time")
    }

    @Test(.disabled(if: getuid() == 0, "File permissions don't restrict root"))
    func aMarkerTheSystemRefusesToReadMeansLocked() throws {
        defer { cleanUp() }
        try ProtectedDataAvailability.createMarker(at: marker)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: marker.path(percentEncoded: false))

        #expect(!ProtectedDataAvailability.probe(marker: marker))

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path(percentEncoded: false))
        #expect(ProtectedDataAvailability.probe(marker: marker))
    }

    @Test(arguments: [
        CocoaError(.fileReadNoPermission) as NSError,
        NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
        NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
        NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))]),
    ])
    func everyKindOfRefusalMeansLocked(_ error: NSError) {
        var created = false

        let available = ProtectedDataAvailability.probe(marker: marker, read: { _ in throw error }, create: { _ in created = true })

        #expect(!available)
        #expect(!created, "a marker that exists isn't made again")
    }

    @Test(arguments: [
        CocoaError(.fileReadCorruptFile) as NSError,
        NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)),
        NSError(domain: "SomethingElse", code: 1),
    ])
    func anyOtherFailureCountsAsAvailable(_ error: NSError) {
        #expect(ProtectedDataAvailability.probe(marker: marker, read: { _ in throw error }, create: { _ in }))
    }

    @Test(arguments: [
        CocoaError(.fileReadNoSuchFile) as NSError,
        CocoaError(.fileNoSuchFile) as NSError,
        NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)),
    ])
    func aMarkerThatCantBeMadeStillCountsAsAvailable(_ missing: NSError) {
        var attempts = 0

        let available = ProtectedDataAvailability.probe(marker: marker, read: { _ in throw missing }, create: { _ in
            attempts += 1
            throw CocoaError(.fileWriteNoPermission)
        })

        #expect(available)
        #expect(attempts == 1)
    }

    @Test func aReadableMarkerIsNeverRewritten() {
        var created = false

        #expect(ProtectedDataAvailability.probe(marker: marker, read: { _ in Data() }, create: { _ in created = true }))
        #expect(!created)
    }

    @Test func aCustomAnswerIsAskedEveryTime() {
        let asked = Mutex(0)
        let availability = ProtectedDataAvailability {
            asked.withLock { $0 += 1 }
            return true
        }

        _ = availability.isAvailable
        _ = availability.isAvailable

        #expect(asked.withLock { $0 } == 2)
    }
}
