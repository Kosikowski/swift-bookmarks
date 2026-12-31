@testable import Bookmarks
import BookmarksTesting
import Foundation
import Testing

/// Behaviour the documentation states and nothing else pins: each test fails when the code
/// and the sentence it names stop agreeing.
@Suite("Documented behaviour")
struct DocumentedBehaviourTests {
    /// `BookmarkService.timeout`: "it includes the time the call spends queued behind others
    /// … a call that would have succeeded can fail with `timedOut` without having started".
    @Test(.timeLimit(.minutes(1)))
    func aCallQueuedBehindAHungOneTimesOutWithoutStarting() async throws {
        let engine = Fixtures.engine()
        let executor = BlockingExecutor(label: "tests.narrow", width: 1)
        let patient = BookmarkService(engine: engine, executor: executor, timeout: nil, ledger: ScopeLedger())
        let hurried = BookmarkService(engine: engine, executor: executor, timeout: .milliseconds(50), ledger: ScopeLedger())
        let slow = try await Fixtures.adoptFolder("/Users/me/Slow", engine: engine)
        let healthy = try await Fixtures.adoptFolder("/Users/me/Healthy", engine: engine)
        let gate = engine.holdResolution(of: "/Users/me/Slow")
        let hung = Task { try await patient.resolve(slow) }
        await gate.waitUntilReached()
        let resolutionsBefore = engine.calls.resolutions

        let error = await #expect(throws: BookmarkError.self) { try await hurried.resolve(healthy) }

        #expect(error?.failure == .timedOut)
        #expect(engine.calls.resolutions == resolutionsBefore, "the healthy bookmark was never tried")
        gate.open()
        _ = try await hung.value
        // With the queue free again, the same call succeeds.
        #expect(try await hurried.resolve(healthy).displayPath == "/Users/me/Healthy/")
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutATimeoutAQueuedCallWaitsItsTurn() async throws {
        let engine = Fixtures.engine()
        let executor = BlockingExecutor(label: "tests.narrow", width: 1)
        let service = BookmarkService(engine: engine, executor: executor, timeout: nil, ledger: ScopeLedger())
        let slow = try await Fixtures.adoptFolder("/Users/me/Slow", engine: engine)
        let healthy = try await Fixtures.adoptFolder("/Users/me/Healthy", engine: engine)
        let gate = engine.holdResolution(of: "/Users/me/Slow")
        let hung = Task { try await service.resolve(slow) }
        await gate.waitUntilReached()

        let queued = Task { try await service.resolve(healthy) }
        for _ in 0..<20 { await Task.yield() }
        gate.open()

        _ = try await hung.value
        #expect(try await queued.value.displayPath == "/Users/me/Healthy/")
    }

    /// `StorePolicy.limit`: "Leases don't protect a record: one that is evicted while leased
    /// keeps its access until its leases end, and `evictions` still reports it. Pin a record
    /// to keep it."
    @Suite("A record evicted while leased")
    struct EvictedWhileLeased {
        @Test(.timeLimit(.minutes(1)))
        func isReportedAndItsLeaseStaysActive() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            let evictions = harness.store.evictions()
            try await harness.add("open", "/Users/me/Open")
            let lease = try await harness.store.lease("open")

            try await harness.add("next", "/Users/me/Next")

            var reported: StoreEviction<String, Tag>?
            for await eviction in evictions {
                reported = eviction
                break
            }
            #expect(reported?.key == "open")
            #expect(reported?.reason == .limit)
            #expect(lease.isActive, "the lease is how the app knows the item is still in use")
            #expect(harness.engine.isAccessing("/Users/me/Open"))
            #expect(try await harness.store.keys() == ["next"])
            lease.end()
            #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
        }

        @Test func aPinnedRecordIsKeptInstead() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            try await harness.add("open", "/Users/me/Open")
            try await harness.store.setPinned(true, for: "open")
            let lease = try await harness.store.lease("open")

            try await harness.add("next", "/Users/me/Next")

            #expect(try await harness.store.keys() == ["open", "next"], "over its limit rather than without the pinned record")
            lease.end()
        }

        @Test func theStoreNoLongerCountsItAsLeased() async throws {
            let harness = StoreHarness(policy: StorePolicy(limit: 1))
            try await harness.add("open", "/Users/me/Open")
            let lease = try await harness.store.lease("open")

            try await harness.add("next", "/Users/me/Next")

            #expect(harness.store.activeKeys.isEmpty, "the key is gone, so only the lease itself says it's in use")
            #expect(harness.store.activeLease(for: "open") == nil)
            lease.end()
        }
    }

    /// `MigrationMarker.userDefaults`: "When several processes share the base persistence …
    /// pass the group's `suiteName`, so the migration that one of them ran counts for all."
    @Suite("Migration markers in UserDefaults")
    struct Markers {
        let suite = "swift-bookmarks.tests.\(UUID().uuidString)"
        let otherSuite = "swift-bookmarks.tests.\(UUID().uuidString)"

        func cleanUp() {
            for name in [suite, otherSuite] {
                UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            }
        }

        @Test func twoMarkersOnTheSameSuiteShareCompletion() {
            defer { cleanUp() }
            let app = MigrationMarker.userDefaults(key: "migrated", suiteName: suite)
            let appExtension = MigrationMarker.userDefaults(key: "migrated", suiteName: suite)

            #expect(!appExtension.isComplete)
            app.markComplete()

            #expect(appExtension.isComplete)
        }

        @Test func markersOnDifferentSuitesDoNot() {
            defer { cleanUp() }
            let app = MigrationMarker.userDefaults(key: "migrated", suiteName: suite)
            let elsewhere = MigrationMarker.userDefaults(key: "migrated", suiteName: otherSuite)

            app.markComplete()

            #expect(app.isComplete)
            #expect(!elsewhere.isComplete)
        }

        @Test func differentKeysOnOneSuiteAreSeparateMigrations() {
            defer { cleanUp() }
            let first = MigrationMarker.userDefaults(key: "first", suiteName: suite)
            let second = MigrationMarker.userDefaults(key: "second", suiteName: suite)

            first.markComplete()

            #expect(!second.isComplete)
        }

        /// The import that one process ran isn't run again by another that shares the suite.
        @Test func aSecondProcessDoesNotImportAgain() throws {
            defer { cleanUp() }
            let base = InMemoryPersistence<String, Tag>()
            let record = TestRecord(key: "a", data: BookmarkData(Data([1])), kind: .reference, lastKnownPath: "/a", createdAt: Date(timeIntervalSince1970: 0), metadata: Tag(name: "a"))
            let app = MigratingPersistence(base: base, marker: .userDefaults(key: "migrated", suiteName: suite), legacy: { [record] })
            let appExtension = MigratingPersistence(base: base, marker: .userDefaults(key: "migrated", suiteName: suite), legacy: { [record] })

            #expect(try app.load() == [record])
            try base.save([])

            #expect(try appExtension.load().isEmpty, "the user emptied the store; the legacy data must not come back")
        }
    }

    /// Design §13, "Logging and privacy": only counts and failure names are public in logs.
    /// Paths, file names, defaults keys and error descriptions can name a user's files.
    @Test func logsMakeOnlyCountsAndFailureNamesPublic() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 40, "the sources were found")
        let allowed: Set<String> = ["count", "stored.preserved.count", "failure.caseName"]
        var publicValues: [String] = []

        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /\\\(([^()]*(?:\([^()]*\))?[^()]*), privacy: \.public\)/) {
                let expression = String(match.1).trimmingCharacters(in: .whitespaces)
                publicValues.append(expression)
                #expect(allowed.contains(expression), "\(file.lastPathComponent) logs \(expression) as public")
            }
        }

        #expect(publicValues.count >= 4, "the pattern still finds the public values there are")
        #expect(!publicValues.contains { $0.contains("lastPathComponent") || $0.contains("path") || $0 == "key" })
    }

    @Test func thePublicLogPatternCatchesAFileName() {
        // The check above is only as good as its pattern: this is a line it must flag.
        let line = #"Log.persistence.error("Stored bookmarks in \(url.lastPathComponent, privacy: .public) are unreadable")"#

        let found = line.matches(of: /\\\(([^()]*(?:\([^()]*\))?[^()]*), privacy: \.public\)/).map { String($0.1) }

        #expect(found == ["url.lastPathComponent"])
    }
}
