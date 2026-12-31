@testable import Bookmarks
import BookmarksTesting
import Foundation
import Testing

/// What the store decides before a suspension must still hold when it acts on it: these
/// tests change the records, or cancel the caller, in the gap.
@Suite("BookmarkStore: consistency across suspensions")
struct StoreConsistencyTests {
    static func pathOnly(_ key: String, _ path: String, in harness: StoreHarness, accessible: Bool = true) async throws -> TestRecord {
        harness.engine.addItem(at: path)
        if accessible {
            harness.engine.makeAccessibleWithoutGrant(path)
        }
        return try await harness.store.add(pathOnly: URL(filePath: path), key: key, metadata: Tag(name: key))
    }

    static let denied = CocoaError(.fileReadNoPermission) as NSError

    @Suite("A path-only record that got its bookmark meanwhile")
    struct UpgradedMeanwhile {
        /// Starts refreshing every status, held on the first record, with `a` still path-only
        /// in what the refresh read.
        func heldRefresh(_ harness: StoreHarness) async throws -> (gate: FakeBookmarkEngine.Gate, refresh: Task<[String], any Error>) {
            try await harness.add("slow", "/Users/me/Slow")
            _ = try await StoreConsistencyTests.pathOnly("a", "/Users/me/A", in: harness)
            let gate = harness.engine.holdResolution(of: "/Users/me/Slow")
            let store = harness.store
            let refresh = Task { try await store.refreshStatuses(includingAvailable: true) }
            await gate.waitUntilReached()
            return (gate, refresh)
        }

        @Test(.timeLimit(.minutes(1)))
        func isNotMarkedByTheFailureOfItsOldPath() async throws {
            let harness = StoreHarness()
            let (gate, refresh) = try await heldRefresh(harness)
            try await harness.store.lease("a").end()
            harness.engine.failCreation(of: "/Users/me/A", with: StoreConsistencyTests.denied, times: 1)

            gate.open()
            _ = try await refresh.value

            let record = try #require(try await harness.store.record("a"))
            #expect(record.hasBookmark)
            #expect(record.status == .available)
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test(.timeLimit(.minutes(1)))
        func isNotDroppedWhenItsItemMovedAway() async throws {
            let harness = StoreHarness(policy: StorePolicy(failureHandling: .dropMissing))
            let evictions = harness.store.evictions()
            let (gate, refresh) = try await heldRefresh(harness)
            try await harness.store.lease("a").end()
            harness.engine.moveItem(from: "/Users/me/A", to: "/Users/me/Moved")

            gate.open()
            _ = try await refresh.value

            let record = try #require(try await harness.store.record("a"))
            #expect(record.hasBookmark)
            try await harness.store.withAccess(to: "a") { url in
                #expect(url.path(percentEncoded: false) == "/Users/me/Moved/")
            }
            try await harness.store.forget("slow")
            let dropped = Task { () -> [String] in
                var keys: [String] = []
                for await eviction in evictions { keys.append(eviction.key) }
                return keys
            }
            dropped.cancel()
            #expect(await dropped.value.isEmpty)
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test(.timeLimit(.minutes(1)))
        func isStillMarkedWhenNothingChangedMeanwhile() async throws {
            let harness = StoreHarness()
            let (gate, refresh) = try await heldRefresh(harness)
            harness.engine.failCreation(of: "/Users/me/A", with: StoreConsistencyTests.denied, times: 1)

            gate.open()
            _ = try await refresh.value

            #expect(try await harness.store.record("a")?.status.failure == .denied)
        }
    }

    @Suite("A path-only record another process moved")
    struct MovedElsewhere {
        @Test(.timeLimit(.minutes(1)))
        func aLeaseInProgressEndsUpOnTheNewPath() async throws {
            let harness = StoreHarness()
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/P1", in: harness)
            harness.engine.addItem(at: "/Users/me/P2")
            harness.engine.makeAccessibleWithoutGrant("/Users/me/P2")
            let gate = harness.engine.holdCreation(of: "/Users/me/P1")
            let store = harness.store
            let pending = Task { try await store.lease("a") }
            await gate.waitUntilReached()
            var moved = original
            moved.lastKnownPath = "/Users/me/P2"
            harness.persistence.replaceStoredRecords([moved])
            try await store.reload()

            gate.open()
            let lease = try await pending.value

            #expect(lease.url.path(percentEncoded: false) == "/Users/me/P2/")
            #expect(harness.saved.first?.lastKnownPath == "/Users/me/P2")
            #expect(harness.saved.first?.hasBookmark == true)
            lease.end()
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test(.timeLimit(.minutes(1)))
        func aFailureOfTheOldPathLeavesTheNewOneAlone() async throws {
            let harness = StoreHarness(policy: StorePolicy(failureHandling: .dropMissing))
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/P1", in: harness)
            let gate = harness.engine.holdCreation(of: "/Users/me/P1")
            let store = harness.store
            let pending = Task { try await store.refreshStatuses() }
            await gate.waitUntilReached()
            harness.engine.removeItem(at: "/Users/me/P1")
            var moved = original
            moved.lastKnownPath = "/Users/me/P2"
            harness.persistence.replaceStoredRecords([moved])
            try await store.reload()

            gate.open()
            _ = try await pending.value

            let record = try #require(try await store.record("a"))
            #expect(record.lastKnownPath == "/Users/me/P2")
            #expect(record.status == .unknown)
        }

        @Test func aStoreThatKeepsStateInMemoryTakesTheNewPath() async throws {
            let persistence = ScriptedPersistence<String, Tag>(storesRecordState: false)
            let engine = Fixtures.engine()
            let store = TestStore(persistence: persistence, service: Fixtures.service(engine))
            engine.addItem(at: "/Users/me/P1")
            let original = try await store.add(pathOnly: URL(filePath: "/Users/me/P1"), key: "a", metadata: Tag(name: "a"))
            var moved = original
            moved.lastKnownPath = "/Users/me/P2"
            moved.fileIdentity = nil
            persistence.replaceStoredRecords([moved])

            try await store.reload()
            try await store.updateMetadata("a") { $0.name = "renamed" }

            #expect(try await store.record("a")?.lastKnownPath == "/Users/me/P2")
            #expect(persistence.storedRecords.first?.lastKnownPath == "/Users/me/P2")
        }
    }

    @Suite("Cancelled callers")
    struct Cancelled {
        let harness = StoreHarness()

        /// Runs `body` in a task that is cancelled before it starts.
        func cancelled<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async -> TestStore.Failure? {
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await body()
            }
            do {
                _ = try await task.value
                return nil
            } catch {
                return error as? TestStore.Failure
            }
        }

        @Test func addingAPathStoresNothing() async throws {
            try await harness.add("a", "/Users/me/A")
            let store = harness.store

            let error = await cancelled { try await store.add(pathOnly: URL(filePath: "/Users/me/A"), key: "b", metadata: Tag(name: "b")) }

            #expect(error?.bookmarkFailure == .cancelled)
            #expect(try await store.keys() == ["a"], "without an identity the duplicate would have gone unnoticed")
        }

        @Test func updatingAPathKeepsTheIdentity() async throws {
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/A", in: harness)
            harness.engine.addItem(at: "/Users/me/B")
            let store = harness.store

            let error = await cancelled { try await store.updateLastKnownPath("a", to: URL(filePath: "/Users/me/B")) }

            #expect(error?.bookmarkFailure == .cancelled)
            #expect(try await store.record("a") == original)
            #expect(original.fileIdentity != nil)
        }

        @Test func matchingAKeyThrowsInsteadOfFindingNothing() async throws {
            try await harness.add("a", "/Users/me/A")
            harness.engine.moveItem(from: "/Users/me/A", to: "/Users/me/Moved")
            let store = harness.store

            let error = await cancelled { try await store.key(matching: URL(filePath: "/Users/me/Moved")) }

            #expect(error?.bookmarkFailure == .cancelled)
            #expect(try await store.key(matching: URL(filePath: "/Users/me/Moved")) == "a")
        }

        @Test func copyingARecordStoresNothing() async throws {
            let other = StoreHarness()
            let source = try await other.add("a", "/Users/me/A")
            let store = harness.store

            let error = await cancelled { try await store.add(copyOf: source, key: "copy", metadata: Tag(name: "copy")) }

            #expect(error?.bookmarkFailure == .cancelled)
            #expect(try await store.keys().isEmpty)
        }

        @Test func aCoveringLeaseThrows() async throws {
            try await harness.add("a", "/Users/me/A")
            let store = harness.store

            let error = await cancelled { try await store.lease(covering: URL(filePath: "/Users/me/A/file"))?.end() }

            #expect(error?.bookmarkFailure == .cancelled)
            #expect(harness.engine.isBalanced)
        }

        @Test func aVolumeThatDoesNotAnswerStillCountsAsNoIdentity() async throws {
            // Only cancellation is an error: an item that can't be inspected is stored by path.
            let record = try await harness.store.add(pathOnly: URL(filePath: "/Users/me/Nowhere"), key: "a", metadata: Tag(name: "a"))

            #expect(record.fileIdentity == nil)
        }
    }

    @Suite("Covering leases of items that moved")
    struct CoveringMovedItems {
        let harness = StoreHarness()

        @Test func anItemThatMovedAwayDoesNotCover() async throws {
            try await harness.add("a", "/Users/me/A")
            harness.engine.moveItem(from: "/Users/me/A", to: "/Users/me/B")

            let lease = try await harness.store.lease(covering: URL(filePath: "/Users/me/A/file"))

            #expect(lease == nil)
            #expect(harness.store.activeKeys.isEmpty)
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func aShallowerItemThatStillCoversIsUsedInstead() async throws {
            try await harness.add("home", "/Users/me")
            try await harness.add("a", "/Users/me/A")
            harness.engine.moveItem(from: "/Users/me/A", to: "/Elsewhere/A")

            let lease = try #require(try await harness.store.lease(covering: URL(filePath: "/Users/me/A/file")))

            #expect(lease.url.path(percentEncoded: false) == "/Users/me/")
            #expect(lease.url(forDescendant: URL(filePath: "/Users/me/A/file")) != nil)
            #expect(harness.store.activeKeys == ["home"])
            lease.end()
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func anItemThatMovedIsFoundAtItsNewPlaceAfterwards() async throws {
            try await harness.add("a", "/Users/me/A")
            harness.engine.moveItem(from: "/Users/me/A", to: "/Users/me/B")
            _ = try await harness.store.lease(covering: URL(filePath: "/Users/me/A/file"))

            let lease = try #require(try await harness.store.lease(covering: URL(filePath: "/Users/me/B/file")))

            #expect(lease.url.path(percentEncoded: false) == "/Users/me/B/")
            lease.end()
        }

        @Test func aFailureIsStillThrownWhenNothingElseCovers() async throws {
            try await harness.add("a", "/Users/me/A")
            harness.engine.removeItem(at: "/Users/me/A")

            let error = await #expect(throws: TestStore.Failure.self) {
                try await harness.store.lease(covering: URL(filePath: "/Users/me/A/file"))
            }

            #expect(error?.bookmarkFailure == .missing)
        }
    }

    @Suite("Re-granting")
    struct Regranting {
        @Test func anotherItemWithoutAnIdentityDoesNotInheritTheOldOne() async throws {
            let harness = StoreHarness()
            let original = try await harness.add("a", "/Users/me/A")
            harness.engine.mountVolume(at: "/Volumes/Plain")
            harness.engine.removeVolumeUUID(ofVolumeAt: "/Volumes/Plain")

            let regranted = try await harness.store.regrant("a", with: harness.grant("/Volumes/Plain/B"))

            #expect(original.fileIdentity != nil)
            #expect(regranted.fileIdentity == nil)
            #expect(regranted.lastKnownPath == "/Volumes/Plain/B")
            // The first item is no longer stored, so it can be added again and isn't found.
            #expect(try await harness.store.key(matching: URL(filePath: "/Users/me/A")) == nil)
            let again = try await harness.store.add(harness.engine.grant("/Users/me/A", origin: .openPanel), key: "b", metadata: Tag(name: "b"))
            #expect(again.key == "b")
        }

        @Test func theSameItemKeepsItsIdentity() async throws {
            let harness = StoreHarness()
            let original = try await harness.add("a", "/Users/me/A")

            let regranted = try await harness.store.regrant("a", with: harness.engine.grant("/Users/me/A", origin: .openPanel))

            #expect(regranted.fileIdentity == original.fileIdentity)
            #expect(regranted.fileIdentity != nil)
        }

        @Test(.timeLimit(.minutes(1)))
        func theSameItemCheckUsesTheRecordAsStoredWhenSaving() async throws {
            let harness = StoreHarness(policy: StorePolicy(requiresSameItemOnRegrant: true))
            let original = try await harness.add("a", "/Users/me/A")
            let gate = harness.engine.holdCreation(of: "/Users/me/A")
            let store = harness.store
            let grant = harness.engine.grant("/Users/me/A", origin: .openPanel)
            let pending = Task { try await store.regrant("a", with: grant) }
            await gate.waitUntilReached()
            // Another process gives the key another item while this one is adopting.
            harness.engine.addItem(at: "/Users/me/C")
            var replaced = original
            replaced.data = try await Fixtures.adoptFolder("/Users/me/C", engine: harness.engine)
            replaced.lastKnownPath = "/Users/me/C"
            replaced.fileIdentity = harness.engine.fileIdentity(of: URL(filePath: "/Users/me/C"))
            harness.persistence.replaceStoredRecords([replaced])

            gate.open()
            let error = await #expect(throws: TestStore.Failure.self) { try await pending.value }

            guard case .differentItem("a") = error else {
                Issue.record("Expected differentItem, got \(String(describing: error))")
                return
            }
            #expect(harness.saved == [replaced])
            #expect(try await store.record("a") == replaced)
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func aKeyAnotherProcessAddedCanBeRegranted() async throws {
            let harness = StoreHarness()
            let other = StoreHarness()
            let foreign = try await other.add("b", "/Users/me/B")
            try await harness.store.load()
            harness.persistence.replaceStoredRecords([foreign])

            let record = try await harness.store.regrant("b", with: harness.grant("/Users/me/B"))

            #expect(record.key == "b")
            #expect(record.hasBookmark)
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func anUnknownKeyStillFailsAndGivesUpTheGrant() async throws {
            let harness = StoreHarness()

            let error = await #expect(throws: TestStore.Failure.self) {
                try await harness.store.regrant("nope", with: harness.grant("/Users/me/B"))
            }

            guard case .notFound("nope") = error else {
                Issue.record("Expected notFound, got \(String(describing: error))")
                return
            }
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func aFailedReloadForAnUnknownKeyGivesUpTheGrant() async throws {
            let harness = StoreHarness()
            try await harness.store.load()
            harness.persistence.failLoads(1)

            let error = await #expect(throws: TestStore.Failure.self) {
                try await harness.store.regrant("nope", with: harness.grant("/Users/me/B"))
            }

            guard case .persistence = error else {
                Issue.record("Expected a persistence error, got \(String(describing: error))")
                return
            }
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }
    }

    @Suite("Validation and saving as one step")
    struct ValidatedAdds {
        @Test(.timeLimit(.minutes(1)))
        func concurrentOverlappingAddsCannotBothPass() async throws {
            let harness = StoreHarness(policy: StorePolicy(validators: [.noOverlap]))
            let outer = harness.grant("/Users/me/A")
            let inner = harness.grant("/Users/me/A/sub")
            let gate = harness.engine.holdCreation(of: "/Users/me/A")
            let store = harness.store
            let first = Task { try await store.add(outer, key: "outer", metadata: Tag(name: "outer")) }
            await gate.waitUntilReached()
            let second = Task { try await store.add(inner, key: "inner", metadata: Tag(name: "inner")) }
            // The second add is either waiting for the first or, without the fix, already
            // validated against an empty store.
            for _ in 0..<50 { await Task.yield() }

            gate.open()
            _ = try await first.value
            let error = await #expect(throws: TestStore.Failure.self) { try await second.value }

            #expect(error?.bookmarkFailure == .refused(.insideExisting(existing: "/Users/me/A")))
            #expect(try await store.keys() == ["outer"])
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test(.timeLimit(.minutes(1)))
        func aKeysOwnValidatorsCountToo() async throws {
            let harness = StoreHarness(validatorsForKey: { _ in [.noDuplicate] })
            let one = harness.grant("/Users/me/A")
            let two = harness.engine.grant("/Users/me/A", origin: .openPanel)
            let gate = harness.engine.holdCreation(of: "/Users/me/A")
            let store = harness.store
            let first = Task { try await store.add(one, key: "one", metadata: Tag(name: "one")) }
            await gate.waitUntilReached()
            let second = Task { try await store.add(two, key: "two", metadata: Tag(name: "two")) }
            for _ in 0..<50 { await Task.yield() }

            gate.open()
            _ = try await first.value
            let error = await #expect(throws: TestStore.Failure.self) { try await second.value }

            #expect(error?.bookmarkFailure == .refused(.duplicate(path: "/Users/me/A")))
            #expect(try await store.keys() == ["one"])
        }

        @Test(.timeLimit(.minutes(1)))
        func addsWithoutValidatorsDoNotWaitForEachOther() async throws {
            let harness = StoreHarness()
            let slow = harness.grant("/Users/me/Slow")
            let gate = harness.engine.holdCreation(of: "/Users/me/Slow")
            let store = harness.store
            let held = Task { try await store.add(slow, key: "slow", metadata: Tag(name: "slow")) }
            await gate.waitUntilReached()

            try await harness.add("quick", "/Users/me/Quick")

            #expect(try await store.keys() == ["quick"])
            gate.open()
            _ = try await held.value
            #expect(try await store.keys() == ["quick", "slow"])
        }

        @Test(.timeLimit(.minutes(1)))
        func aFailedAddLetsTheNextOneIn() async throws {
            let harness = StoreHarness(policy: StorePolicy(validators: [.noOverlap]))
            harness.engine.addItem(at: "/Users/me/A")
            harness.engine.failCreation(of: "/Users/me/A", with: StoreConsistencyTests.denied, times: 1)

            await #expect(throws: TestStore.Failure.self) { try await harness.add("a", "/Users/me/A") }
            try await harness.add("a", "/Users/me/A")
            try await harness.store.regrant("a", with: harness.engine.grant("/Users/me/A", origin: .openPanel))

            #expect(try await harness.store.keys() == ["a"])
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }
    }

    @Suite("A change that fails on what is stored")
    struct FailedChanges {
        @Test func reportsTheRecordsAsStoredAfterwards() async throws {
            let harness = StoreHarness()
            try await harness.add("a", "/Users/me/A")
            let changes = try await harness.store.updates()
            harness.persistence.replaceStoredRecords([])

            let error = await #expect(throws: TestStore.Failure.self) { try await harness.store.markUsed("a") }

            guard case .notFound("a") = error else {
                Issue.record("Expected notFound, got \(String(describing: error))")
                return
            }
            #expect(try await harness.store.record("a") == nil)
            #expect(harness.store.snapshot.records.isEmpty)
            #expect(await collect(changes, count: 1) == ["removed a"])
            #expect(harness.persistence.saveCount == 1, "only the add was saved")
        }

        @Test func takesInRecordsAnotherProcessAdded() async throws {
            let harness = StoreHarness()
            let other = StoreHarness()
            try await harness.add("a", "/Users/me/A")
            let foreign = try await other.add("b", "/Users/me/B")
            harness.persistence.replaceStoredRecords(harness.saved + [foreign])

            await #expect(throws: TestStore.Failure.self) { try await harness.store.markUsed("missing") }

            #expect(try await harness.store.keys() == ["a", "b"])
        }

        @Test func leavesEverythingAloneWhenNothingElseChanged() async throws {
            let harness = StoreHarness()
            let record = try await harness.add("a", "/Users/me/A")

            await #expect(throws: TestStore.Failure.self) { try await harness.store.setPinned(true, for: "missing") }

            #expect(try await harness.store.records() == [record])
            #expect(harness.saved == [record])
        }

        @Test func aFailedSaveStillLeavesMemoryAsItWas() async throws {
            let harness = StoreHarness()
            let record = try await harness.add("a", "/Users/me/A")
            harness.persistence.replaceStoredRecords([])
            harness.persistence.failSaves(1)

            await #expect(throws: TestStore.Failure.self) { try await harness.add("b", "/Users/me/B") }

            #expect(try await harness.store.records() == [record])
        }
    }

    /// Documented on `updates(bufferingPolicy:)` and `evictions(bufferingPolicy:)`.
    @Suite("Bounded subscribers")
    struct BoundedSubscribers {
        @Test(.timeLimit(.minutes(1)))
        func keepOnlyTheNewestUpdatesSoTheSnapshotIsTheTruth() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            try await harness.add("a", "/Users/me/A")
            let updates = try await harness.store.updates(bufferingPolicy: .bufferingNewest(1))

            // One add past the limit is two changes; nothing reads in between.
            try await harness.add("b", "/Users/me/B")
            try await harness.store.forget("b")

            var first: String?
            for await update in updates {
                if case .change(let change) = update { first = change.summary }
                break
            }
            #expect(first == "removed b", "the initial records and the earlier changes were dropped")
            #expect(harness.store.snapshot.records.isEmpty)
        }

        @Test(.timeLimit(.minutes(1)))
        func anUnboundedSubscriberGetsEveryChangeInOrder() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            try await harness.add("a", "/Users/me/A")
            let updates = try await harness.store.updates()

            try await harness.add("b", "/Users/me/B")
            try await harness.store.forget("b")

            #expect(await collect(updates, count: 3) == ["removed a", "added b", "removed b"])
        }

        @Test(.timeLimit(.minutes(1)))
        func aBoundedEvictionSubscriberMissesEvictions() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            let evictions = harness.store.evictions(bufferingPolicy: .bufferingNewest(1))
            for key in ["a", "b", "c"] {
                try await harness.add(key, "/Users/me/\(key)")
            }

            var first: String?
            for await eviction in evictions {
                first = eviction.key
                break
            }
            #expect(first == "b", "the eviction of a was dropped, so its data would never be cleared")
        }
    }

    @Suite("Last use")
    struct LastUse {
        @Test func mergingAnOlderCopyNeverMovesItBackwards() async throws {
            let harness = StoreHarness(policy: StorePolicy(duplicates: .returnExisting))
            let old = StoreHarness()
            let stale = try await old.add("old", "/Users/me/A")
            harness.clock.advance(by: 500)
            let recent = try await harness.add("a", "/Users/me/A")

            let merged = try await harness.store.add(copyOf: stale, key: "copy", metadata: Tag(name: "copy"))

            #expect(merged.key == "a")
            #expect(try #require(stale.lastUsedAt) < recent.lastUsedAt!)
            #expect(merged.lastUsedAt == recent.lastUsedAt)
        }

        @Test func mergingANewerCopyMovesItForwards() async throws {
            let harness = StoreHarness(policy: StorePolicy(duplicates: .returnExisting))
            let newer = StoreHarness()
            try await harness.add("a", "/Users/me/A")
            newer.clock.advance(by: 500)
            let fresh = try await newer.add("new", "/Users/me/A")

            let merged = try await harness.store.add(copyOf: fresh, key: "copy", metadata: Tag(name: "copy"))

            #expect(merged.lastUsedAt == fresh.lastUsedAt)
        }

        @Test func aPathForABookmarkedItemNeverMovesItBackwards() async throws {
            let harness = StoreHarness(policy: StorePolicy(duplicates: .returnExisting))
            let recent = try await harness.add("a", "/Users/me/A")
            harness.clock.advance(by: -500)

            let merged = try await harness.store.add(pathOnly: URL(filePath: "/Users/me/A"), key: "b", metadata: Tag(name: "b"))

            #expect(merged.key == "a")
            #expect(merged.lastUsedAt == recent.lastUsedAt)
        }
    }

    @Suite("Pointing a path-only record at the path it has")
    struct SamePath {
        let harness = StoreHarness()

        @Test func refreshesItWhenTheFileWasReplaced() async throws {
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/Notes.md", in: harness, accessible: false)
            _ = try? await harness.store.lease("a")
            #expect(try await harness.store.record("a")?.status.failure == .denied)
            harness.engine.replaceItem(at: "/Users/me/Notes.md")

            let record = try await harness.store.updateLastKnownPath("a", to: URL(filePath: "/Users/me/Notes.md"))

            #expect(record.fileIdentity != nil)
            #expect(record.fileIdentity != original.fileIdentity)
            #expect(record.status == .unknown)
            #expect(harness.saved == [record])
        }

        @Test func savesNothingWhenTheSameFileIsThere() async throws {
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/Notes.md", in: harness)
            let saves = harness.persistence.saveCount

            let record = try await harness.store.updateLastKnownPath("a", to: URL(filePath: "/Users/me/Notes.md"))

            #expect(record == original)
            #expect(harness.persistence.saveCount == saves)
        }

        @Test func keepsWhatIsKnownWhenTheFileIsGone() async throws {
            let original = try await StoreConsistencyTests.pathOnly("a", "/Users/me/Notes.md", in: harness)
            harness.engine.removeItem(at: "/Users/me/Notes.md")

            let record = try await harness.store.updateLastKnownPath("a", to: URL(filePath: "/Users/me/Notes.md"))

            #expect(record == original)
        }

        @Test func aReplacedFileStoredUnderAnotherKeyIsStillADuplicate() async throws {
            try await harness.add("other", "/Users/me/Other")
            _ = try await StoreConsistencyTests.pathOnly("a", "/Users/me/Notes.md", in: harness)

            let error = await #expect(throws: TestStore.Failure.self) {
                try await harness.store.updateLastKnownPath("a", to: URL(filePath: "/Users/me/Other"))
            }

            guard case .duplicate(of: "other") = error else {
                Issue.record("Expected a duplicate, got \(String(describing: error))")
                return
            }
        }
    }
}
