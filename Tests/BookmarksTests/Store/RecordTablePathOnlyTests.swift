@testable import Bookmarks
import Foundation
import Testing

/// A path-only record is resolved by its path, so its path and its upgrade to a bookmark
/// decide whether work started on an older state of it still applies.
@Suite("RecordTable: path-only records")
struct RecordTablePathOnlyTests {
    typealias Table = RecordTable<String, Tag>

    static let date = RecordTableTests.date
    static let made = BookmarkData(Data("made".utf8))

    static func pathOnly(_ key: String, path: String? = nil, identity: FileIdentity? = nil, status: RecordStatus = .unknown) -> TestRecord {
        TestRecord(
            key: key,
            data: nil,
            kind: .appScoped(.readWrite),
            lastKnownPath: path ?? "/\(key)",
            fileIdentity: identity,
            status: status,
            createdAt: date,
            metadata: Tag(name: key)
        )
    }

    /// Gives the path-only record its bookmark, as a successful lease does.
    static func upgrade(_ table: inout Table, _ snapshot: Table.Snapshot) -> Table.Outcome {
        let resolution = Table.Resolution(
            originalData: made,
            refreshedData: nil,
            path: snapshot.record.lastKnownPath,
            identity: nil,
            date: date,
            madeKind: .appScoped(.readWrite)
        )
        return table.applySuccess(resolution, to: snapshot)
    }

    @Suite("Failures from before the record got its bookmark")
    struct StaleFailures {
        @Test func neverMarkTheRecord() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let stale = try #require(table.snapshot("a"))
            #expect(RecordTablePathOnlyTests.upgrade(&table, stale) == .changed)
            _ = table.takeChanges(since: table)

            let transaction = RecordTableTests.transaction(&table) {
                $0.applyFailure(.denied, to: stale, dropping: false, at: RecordTablePathOnlyTests.date)
            }

            #expect(transaction.changes.isEmpty)
            #expect(table["a"]?.status == .available)
            #expect(table["a"]?.data == RecordTablePathOnlyTests.made)
        }

        @Test func neverDropTheRecord() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let stale = try #require(table.snapshot("a"))
            _ = RecordTablePathOnlyTests.upgrade(&table, stale)
            _ = table.takeChanges(since: table)

            let transaction = RecordTableTests.transaction(&table) {
                $0.applyFailure(.missing, to: stale, dropping: true, at: RecordTablePathOnlyTests.date)
            }

            #expect(transaction.changes.isEmpty)
            #expect(transaction.evictions.isEmpty)
            #expect(table["a"]?.data == RecordTablePathOnlyTests.made)
        }

        @Test func stillApplyWhileTheRecordIsAsTheSnapshotHeldIt() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let snapshot = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) {
                $0.applyFailure(.denied, to: snapshot, dropping: false, at: RecordTablePathOnlyTests.date)
            }

            #expect(transaction.changes == ["updated a"])
            #expect(table["a"]?.status.failure == .denied)
        }

        @Test func stillApplyToABookmarkedRecordWhosePathMoved() throws {
            // A bookmark follows its item, so a new last known path doesn't make the
            // failure of the same bytes any less true.
            var table = RecordTableTests.table("a")
            let snapshot = try #require(table.snapshot("a"))
            _ = table.setLastKnownPath("a", to: "/renamed", identity: nil)

            let transaction = RecordTableTests.transaction(&table) {
                $0.applyFailure(.missing, to: snapshot, dropping: false, at: RecordTablePathOnlyTests.date)
            }

            #expect(table["a"]?.status.failure == .missing)
            #expect(transaction.changes == ["updated a"])
        }

        @Test func aSharedResolutionStillCommitsAfterTheUpgrade() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let shared = try #require(table.snapshot("a"))
            _ = RecordTablePathOnlyTests.upgrade(&table, shared)

            #expect(RecordTablePathOnlyTests.upgrade(&table, shared) == .unchanged)
        }

        @Test func aBookmarkMadeFromTheOldSnapshotNeverReplacesANewerOne() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let stale = try #require(table.snapshot("a"))
            _ = RecordTablePathOnlyTests.upgrade(&table, stale)
            let late = Table.Resolution(
                originalData: BookmarkData(Data("late".utf8)),
                refreshedData: nil,
                path: "/a",
                identity: nil,
                date: RecordTablePathOnlyTests.date,
                madeKind: .appScoped(.readWrite)
            )

            #expect(table.applySuccess(late, to: stale) == .superseded)
            #expect(table["a"]?.data == RecordTablePathOnlyTests.made)
        }
    }

    @Suite("Reloading")
    struct Reloading {
        @Test func aNewPathInvalidatesWorkOnTheOldOne() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", path: "/old")])
            let stale = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) {
                $0.replaceAll(with: [RecordTablePathOnlyTests.pathOnly("a", path: "/new")])
            }

            #expect(transaction.invalidated == ["a"])
            #expect(!table.isCurrent(stale))
            #expect(RecordTablePathOnlyTests.upgrade(&table, stale) == .superseded)
            #expect(table["a"]?.lastKnownPath == "/new")
            #expect(table["a"]?.hasBookmark == false)
        }

        @Test func aFailureForTheOldPathIsIgnored() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", path: "/old")])
            let stale = try #require(table.snapshot("a"))
            table.replaceAll(with: [RecordTablePathOnlyTests.pathOnly("a", path: "/new")])
            _ = table.takeChanges(since: table)

            let transaction = RecordTableTests.transaction(&table) {
                $0.applyFailure(.missing, to: stale, dropping: true, at: RecordTablePathOnlyTests.date)
            }

            #expect(transaction.changes.isEmpty)
            #expect(table["a"]?.lastKnownPath == "/new")
        }

        @Test func theSamePathKeepsWorkCurrent() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a")])
            let snapshot = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) {
                $0.replaceAll(with: [RecordTablePathOnlyTests.pathOnly("a")])
            }

            #expect(transaction.invalidated.isEmpty)
            #expect(table.isCurrent(snapshot))
        }

        @Test func aBookmarkedRecordsNewPathKeepsWorkCurrent() throws {
            var table = RecordTableTests.table("a")
            let snapshot = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) {
                $0.replaceAll(with: [RecordTableTests.record("a", path: "/elsewhere")])
            }

            #expect(transaction.invalidated.isEmpty)
            #expect(table.isCurrent(snapshot))
        }

        @Test func keepingKnownStateTakesAnotherProcessesPath() throws {
            let identity = FileIdentity(volumeUUID: "V", fileID: 1)
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", path: "/old", identity: identity, status: .unavailable(.denied, since: RecordTablePathOnlyTests.date))])

            table.replaceAll(with: [RecordTablePathOnlyTests.pathOnly("a", path: "/new")], keepingKnownState: true)

            #expect(table["a"]?.lastKnownPath == "/new")
            #expect(table["a"]?.fileIdentity == nil, "the identity was read at the old path")
            #expect(table["a"]?.status == .unknown)
        }

        @Test func keepingKnownStateRestoresItForTheSamePath() throws {
            let identity = FileIdentity(volumeUUID: "V", fileID: 1)
            let status = RecordStatus.unavailable(.denied, since: RecordTablePathOnlyTests.date)
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", identity: identity, status: status)])

            table.replaceAll(with: [RecordTablePathOnlyTests.pathOnly("a")], keepingKnownState: true)

            #expect(table["a"]?.fileIdentity == identity)
            #expect(table["a"]?.status == status)
        }
    }

    @Suite("Setting the path")
    struct SettingThePath {
        let first = FileIdentity(volumeUUID: "V", fileID: 1)
        let second = FileIdentity(volumeUUID: "V", fileID: 2)

        @Test func theSamePathWithAnotherItemRefreshesTheRecord() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", identity: first, status: .unavailable(.denied, since: RecordTablePathOnlyTests.date))])
            let stale = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) { $0.setLastKnownPath("a", to: "/a", identity: second) }

            #expect(transaction.result?.fileIdentity == second)
            #expect(transaction.result?.status == .unknown)
            #expect(transaction.changes == ["updated a"])
            #expect(!table.isCurrent(stale))
        }

        @Test func theSamePathWithTheSameItemChangesNothing() throws {
            let status = RecordStatus.unavailable(.denied, since: RecordTablePathOnlyTests.date)
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", identity: first, status: status)])
            let snapshot = try #require(table.snapshot("a"))

            let transaction = RecordTableTests.transaction(&table) { $0.setLastKnownPath("a", to: "/a", identity: first) }

            #expect(transaction.changes.isEmpty)
            #expect(table["a"]?.status == status)
            #expect(table.isCurrent(snapshot))
        }

        @Test func theSamePathWithoutAnIdentityKeepsWhatIsKnown() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", identity: first, status: .available)])

            let transaction = RecordTableTests.transaction(&table) { $0.setLastKnownPath("a", to: "/a", identity: nil) }

            #expect(transaction.changes.isEmpty)
            #expect(table["a"]?.fileIdentity == first)
            #expect(table["a"]?.status == .available)
        }

        @Test func theSamePathNeverTouchesABookmarkedRecord() throws {
            var table = Table([RecordTableTests.record("a", identity: first)])

            let transaction = RecordTableTests.transaction(&table) { $0.setLastKnownPath("a", to: "/a", identity: second) }

            #expect(transaction.changes.isEmpty)
            #expect(table["a"]?.fileIdentity == first)
        }

        @Test func aNewPathTakesTheNewIdentityEvenWhenUnknown() throws {
            var table = Table([RecordTablePathOnlyTests.pathOnly("a", identity: first, status: .available)])

            _ = table.setLastKnownPath("a", to: "/b", identity: nil)

            #expect(table["a"]?.fileIdentity == nil)
            #expect(table["a"]?.status == .unknown)
        }
    }

    @Test func laterPicksTheLaterDateOrTheOneThatExists() {
        let early = Date(timeIntervalSince1970: 1)
        let late = Date(timeIntervalSince1970: 2)

        #expect(Table.later(early, late) == late)
        #expect(Table.later(late, early) == late)
        #expect(Table.later(nil, early) == early)
        #expect(Table.later(early, nil) == early)
        #expect(Table.later(nil, nil) == nil)
    }
}
