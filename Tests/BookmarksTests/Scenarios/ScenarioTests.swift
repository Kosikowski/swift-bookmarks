@testable import Bookmarks
import BookmarksTesting
import Foundation
import Synchronization
import Testing

@Suite("DocumentBookmarks")
struct DocumentBookmarksTests {
    let engine = Fixtures.engine()
    var documents: DocumentBookmarks {
        Fixtures.service(engine).documents(anchoredOn: URL(filePath: "/Users/me/Report.pages"))
    }

    init() {
        engine.addItem(at: "/Users/me/Report.pages", isDirectory: false)
        // The app has the document open, so it holds access to it.
        engine.makeAccessibleWithoutGrant("/Users/me/Report.pages")
        engine.addItem(at: "/Users/me/Images/chart.png", isDirectory: false)
    }

    @Test func createsAndResolvesBookmarksAnchoredOnTheDocument() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))

        let resolved = try await documents.resolve(data)

        #expect(resolved.kind == .documentScoped(.readWrite))
        #expect(resolved.displayPath == "/Users/me/Images/chart.png")
        #expect(engine.creationRequests.last?.document == "/Users/me/Report.pages")
    }

    @Test func staleBookmarksRefreshAnchoredOnTheDocument() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))
        engine.moveItem(from: "/Users/me/Images/chart.png", to: "/Users/me/Images/renamed.png")

        let resolved = try await documents.resolve(data)

        #expect(resolved.wasStale)
        #expect(engine.creationRequests.last?.document == "/Users/me/Report.pages")
        let refreshed = try #require(resolved.refreshedData)
        #expect(try await documents.resolve(refreshed).displayPath == "/Users/me/Images/renamed.png")
        #expect(engine.isBalanced)
    }

    @Test func aDocumentGrantCantBeUsedTwice() async throws {
        let grant = engine.grant("/Users/me/Images/chart.png", origin: .openPanel)
        _ = try await documents.create(for: grant)

        let error = await #expect(throws: BookmarkError.self) { try await documents.create(for: grant) }

        guard case .unsupported = error?.failure else {
            Issue.record("Expected unsupported, got \(String(describing: error))")
            return
        }
        #expect(engine.isBalanced)
    }

    @Test func readOnlyAccess() async throws {
        let readOnly = Fixtures.service(engine).documents(anchoredOn: documents.document, access: .readOnly)

        _ = try await readOnly.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))

        #expect(readOnly.kind == .documentScoped(.readOnly))
        #expect(engine.creationRequests.last?.options == [.securityScope, .securityScopeReadOnly])
    }

    @Test func refusesFolderTargets() async {
        engine.addItem(at: "/Users/me/Images")

        let error = await #expect(throws: BookmarkError.self) {
            try await documents.create(for: engine.grant("/Users/me/Images", origin: .openPanel))
        }

        #expect(error?.failure == .refused(.notFile(path: "/Users/me/Images")))
    }

    @Test func refusesFolderAnchors() async {
        engine.addItem(at: "/Users/me/Package.bundle")
        let documents = Fixtures.service(engine).documents(anchoredOn: URL(filePath: "/Users/me/Package.bundle"))

        let error = await #expect(throws: BookmarkError.self) {
            try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))
        }

        guard case .unsupported = error?.failure else {
            Issue.record("Expected unsupported, got \(String(describing: error))")
            return
        }
    }

    @Test func missingAnchorsAreMissing() async {
        let documents = Fixtures.service(engine).documents(anchoredOn: URL(filePath: "/Users/me/Gone.pages"))

        let error = await #expect(throws: BookmarkError.self) {
            try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))
        }

        #expect(error?.failure == .missing)
    }

    /// As the integration host found on macOS 27: an anchor without a key refuses (256), one
    /// with its own key doesn't match (259).
    @Test func resolvingAgainstAnotherDocumentFails() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))
        engine.addItem(at: "/Users/me/Other.pages", isDirectory: false)
        engine.makeAccessibleWithoutGrant("/Users/me/Other.pages")
        engine.addItem(at: "/Users/me/Images/photo.png", isDirectory: false)
        let other = Fixtures.service(engine).documents(anchoredOn: URL(filePath: "/Users/me/Other.pages"))

        let withoutKey = await #expect(throws: BookmarkError.self) { try await other.resolve(data) }
        _ = try await other.create(for: engine.grant("/Users/me/Images/photo.png", origin: .openPanel))
        let withKey = await #expect(throws: BookmarkError.self) { try await other.resolve(data) }

        #expect(withoutKey?.failure == .denied)
        #expect(withKey?.failure == .needsRegrant)
    }

    @Test func aDeletedTargetIsMissing() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))
        engine.removeItem(at: "/Users/me/Images/chart.png")

        let error = await #expect(throws: BookmarkError.self) { try await documents.resolve(data) }

        #expect(error?.failure == .missing)
        #expect((error?.underlying as? NSError)?.code == NSFileReadCorruptFileError)
    }

    @Test func unsupportedOnIOS() async {
        let engine = Fixtures.engine(Fixtures.iOS)
        engine.addItem(at: "/Documents/Doc.pages", isDirectory: false)
        let documents = Fixtures.service(engine).documents(anchoredOn: URL(filePath: "/Documents/Doc.pages"))

        let error = await #expect(throws: BookmarkError.self) {
            try await documents.create(for: engine.grant("/Documents/Doc.pages", origin: .documentPicker))
        }

        guard case .unsupported = error?.failure else {
            Issue.record("Expected unsupported, got \(String(describing: error))")
            return
        }
    }

    @Test func checksAvailabilityAgainstTheDocument() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .openPanel))

        #expect(await documents.availability(of: data) == .available)
        engine.removeItem(at: "/Users/me/Images/chart.png")
        #expect(await documents.availability(of: data) == .missing)
    }

    @Test func withAccessBalances() async throws {
        let data = try await documents.create(for: engine.grant("/Users/me/Images/chart.png", origin: .fileImporter))

        let name = try await documents.withAccess(to: data) { $0.lastPathComponent }

        #expect(name == "chart.png")
        #expect(engine.isBalanced)
    }
}

@Suite("Handoff")
struct HandoffTests {
    let engine = Fixtures.engine()
    var handoff: Handoff { Fixtures.service(engine).handoff }

    func activeLease() async throws -> AccessLease {
        let data = try await Fixtures.adoptFolder("/Users/me/Shared", engine: engine)
        return try await Fixtures.service(engine).resolve(data).beginAccess()
    }

    @Test func tokensAreImplicitBookmarks() async throws {
        let lease = try await activeLease()
        defer { lease.end() }

        _ = try await handoff.makeToken(for: lease)

        #expect(engine.creationRequests.last?.options == [])
    }

    @Test func receivingTakesOverTheImplicitStart() async throws {
        let lease = try await activeLease()
        let token = try await handoff.makeToken(for: lease)
        lease.end()

        let received = try await handoff.receive(token)

        #expect(received.isActive)
        #expect(received.didStartScope)
        #expect(engine.isAccessing("/Users/me/Shared"))
        #expect(engine.resolutionRequests.last?.options.contains(.withoutImplicitStartAccessing) == false)
        received.end()
        #expect(engine.isBalanced)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTimedOutReceiveStillBalancesTheImplicitStart() async throws {
        let lease = try await activeLease()
        let token = try await handoff.makeToken(for: lease)
        lease.end()
        let gate = engine.holdResolution(of: "/Users/me/Shared")
        let handoff = Fixtures.service(engine, timeout: .milliseconds(30)).handoff
        let stops = engine.calls.stops

        let error = await #expect(throws: BookmarkError.self) { try await handoff.receive(token) }
        gate.open()

        #expect(error?.failure == .timedOut)
        // Balanced before the abandoned resolution even starts access, so wait for its stop.
        while engine.calls.stops == stops || !engine.isBalanced {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(engine.isBalanced)
    }

    @Test func staleTokensRefreshWithoutASecondStart() async throws {
        let lease = try await activeLease()
        let token = try await handoff.makeToken(for: lease)
        lease.end()
        engine.moveItem(from: "/Users/me/Shared", to: "/Users/me/Moved")
        let starts = engine.calls.starts

        let received = try await handoff.receive(token)

        // Resolution's implicit start is the only one: the refresh and the lease reuse it.
        #expect(received.url.path(percentEncoded: false) == "/Users/me/Moved/")
        #expect(engine.calls.starts == starts)
        #expect(engine.outstandingAccess["/Users/me/Moved"] == 1)
        received.end()
        #expect(engine.isBalanced)
    }

    @Test func refusesEndedLeases() async throws {
        let lease = try await activeLease()
        lease.end()

        let error = await #expect(throws: BookmarkError.self) { try await handoff.makeToken(for: lease) }

        #expect(error?.failure == .denied)
    }
}

@Suite("AliasFiles")
struct AliasFilesTests {
    let engine = Fixtures.engine()
    var aliases: AliasFiles { Fixtures.service(engine).aliasFiles }

    @Test func writesAndResolvesAliases() async throws {
        engine.addItem(at: "/Users/me/Target")
        engine.makeAccessibleWithoutGrant("/Users/me/Desktop")

        try await aliases.write(aliasTo: engine.grant("/Users/me/Target", origin: .fileImporter), at: URL(filePath: "/Users/me/Desktop/Target alias"))
        let resolved = try await aliases.resolve(aliasAt: URL(filePath: "/Users/me/Desktop/Target alias"))

        #expect(resolved.kind == .alias)
        #expect(resolved.displayPath == "/Users/me/Target/")
        #expect(engine.creationRequests.last?.options == [.suitableForBookmarkFile])
        #expect(engine.isBalanced)
    }

    @Test func aliasesFollowMoves() async throws {
        engine.addItem(at: "/Users/me/Target")
        engine.makeAccessibleWithoutGrant("/Users/me/Alias")
        try await aliases.write(aliasTo: engine.grant("/Users/me/Target", origin: .fileImporter), at: URL(filePath: "/Users/me/Alias"))
        engine.moveItem(from: "/Users/me/Target", to: "/Users/me/Moved")

        let resolved = try await aliases.resolve(aliasAt: URL(filePath: "/Users/me/Alias"))

        #expect(resolved.wasStale)
        #expect(resolved.displayPath == "/Users/me/Moved/")
    }

    @Test func readsTheStoredBytes() async throws {
        engine.addItem(at: "/Users/me/Target")
        engine.makeAccessibleWithoutGrant("/Users/me/Alias")
        try await aliases.write(aliasTo: engine.grant("/Users/me/Target", origin: .fileImporter), at: URL(filePath: "/Users/me/Alias"))

        let data = try await aliases.data(inAliasAt: URL(filePath: "/Users/me/Alias"))

        #expect(Fixtures.service(engine).recordedValues(in: data)?.path == "/Users/me/Target")
    }

    @Test func missingAliasFilesAreMissing() async {
        let error = await #expect(throws: BookmarkError.self) {
            try await aliases.resolve(aliasAt: URL(filePath: "/Users/me/Nothing"))
        }

        #expect(error?.failure == .missing)
        #expect(error?.lastKnownPath == "/Users/me/Nothing")
    }

    @Test func writeFailuresAreClassified() async throws {
        engine.addItem(at: "/Users/me/Target")
        let engine = engine
        let failing = BookmarkService(engine: RejectingAliasEngine(base: engine), executor: Fixtures.executor).aliasFiles

        let error = await #expect(throws: BookmarkError.self) {
            try await failing.write(aliasTo: engine.grant("/Users/me/Target", origin: .fileImporter), at: URL(filePath: "/Users/me/Alias"))
        }

        #expect(error?.failure == .denied)
    }
}

private struct RejectingAliasEngine: FileSystemEngine {
    let base: FakeBookmarkEngine
    var environment: SandboxEnvironment { base.environment }

    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions, includingResourceValuesFor keys: Set<URLResourceKey>, relativeTo document: URL?) throws -> BookmarkData {
        try base.makeBookmark(for: url, options: options, includingResourceValuesFor: keys, relativeTo: document)
    }

    func resolve(_ data: BookmarkData, options: URL.BookmarkResolutionOptions, relativeTo document: URL?) throws -> (url: URL, isStale: Bool) {
        try base.resolve(data, options: options, relativeTo: document)
    }

    func recordedValues(in data: BookmarkData) -> RecordedValues? { base.recordedValues(in: data) }
    func startAccessing(_ url: URL) -> Bool { base.startAccessing(url) }
    func stopAccessing(_ url: URL) { base.stopAccessing(url) }
    func isVolumeMounted(atPath path: String) -> Bool { base.isVolumeMounted(atPath: path) }
    func fileIdentity(of url: URL) -> FileIdentity? { base.fileIdentity(of: url) }
    func itemInfo(at url: URL) -> ItemInfo? { base.itemInfo(at: url) }
    func namesAreCaseSensitive(at url: URL) -> Bool { base.namesAreCaseSensitive(at: url) }
    func writeAliasFile(_ data: BookmarkData, to url: URL) throws { throw CocoaError(.fileWriteNoPermission) }
    func aliasFileData(at url: URL) throws -> BookmarkData { try base.aliasFileData(at: url) }
}

#if os(macOS)
import AppKit

@Suite("VolumeEvents")
struct VolumeEventsTests {
    @Test func reportsMountsAndUnmounts() async {
        let center = NotificationCenter()
        let stream = VolumeEvents.stream(notificationCenter: center)
        let volume = URL(filePath: "/Volumes/Backup")

        center.post(name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        center.post(name: NSWorkspace.didUnmountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
        center.post(name: NSWorkspace.didMountNotification, object: nil, userInfo: [:])

        var events: [VolumeEvent] = []
        for await event in stream {
            events.append(event)
            if events.count == 2 { break }
        }

        #expect(events == [.mounted(volume), .unmounted(volume)])
        #expect(events.map(\.volumeURL) == [volume, volume])
    }

    @Test func storesRefreshStatusesWhenAVolumeMounts() async throws {
        let harness = StoreHarness()
        harness.engine.mountVolume(at: "/Volumes/Backup")
        try await harness.add("a", "/Volumes/Backup/Builds")
        harness.engine.unmountVolume(at: "/Volumes/Backup")
        _ = try? await harness.store.lease("a")
        let (events, continuation) = AsyncStream<VolumeEvent>.makeStream()
        let volume = URL(filePath: "/Volumes/Backup")

        continuation.yield(.unmounted(volume))
        continuation.finish()
        await harness.store.refreshStatuses(on: events)
        let afterUnmount = try await harness.store.record("a")?.status.failure

        harness.engine.mountVolume(at: "/Volumes/Backup")
        let (mounts, mountContinuation) = AsyncStream<VolumeEvent>.makeStream()
        mountContinuation.yield(.mounted(volume))
        mountContinuation.finish()
        await harness.store.refreshStatuses(on: mounts)

        #expect(afterUnmount == .volumeUnavailable(name: "Backup"))
        #expect(try await harness.store.record("a")?.status == .available)
    }

    @Test func mountRefreshesSurviveLoadFailures() async {
        let harness = StoreHarness()
        harness.persistence.failLoads(1)
        let (events, continuation) = AsyncStream<VolumeEvent>.makeStream()

        continuation.yield(.mounted(URL(filePath: "/Volumes/Backup")))
        continuation.finish()
        await harness.store.refreshStatuses(on: events)

        #expect(harness.persistence.loadCount == 1)
    }

    /// Counts observers, since a notification center doesn't say who is still registered.
    final class CountingCenter: NotificationCenter, @unchecked Sendable {
        private let counts = Mutex((added: 0, removed: 0))

        var added: Int { counts.withLock { $0.added } }
        var removed: Int { counts.withLock { $0.removed } }

        override func addObserver(
            forName name: NSNotification.Name?,
            object: Any?,
            queue: OperationQueue?,
            using block: @escaping @Sendable (Notification) -> Void
        ) -> any NSObjectProtocol {
            counts.withLock { $0.added += 1 }
            return super.addObserver(forName: name, object: object, queue: queue, using: block)
        }

        override func removeObserver(_ observer: Any) {
            counts.withLock { $0.removed += 1 }
            super.removeObserver(observer)
        }
    }

    func post(_ name: Notification.Name, _ volume: URL?, to center: NotificationCenter) {
        center.post(name: name, object: nil, userInfo: volume.map { [NSWorkspace.volumeURLUserInfoKey: $0] })
    }

    @Test(.timeLimit(.minutes(1)))
    func stopsObservingWhenTheConsumerStops() async {
        let center = CountingCenter()
        let volume = URL(filePath: "/Volumes/Backup")
        do {
            let stream = VolumeEvents.stream(notificationCenter: center)
            #expect(center.added == 2, "one observer for mounts, one for unmounts")
            post(NSWorkspace.didMountNotification, volume, to: center)
            for await _ in stream { break }
        }

        while center.removed < 2 { await Task.yield() }
        #expect(center.removed == center.added)
        // Posting to a center nobody observes any more reaches no one and breaks nothing.
        post(NSWorkspace.didMountNotification, volume, to: center)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopsObservingWhenTheConsumingTaskIsCancelled() async {
        let center = CountingCenter()
        let stream = VolumeEvents.stream(notificationCenter: center)
        let consumer = Task {
            for await _ in stream {}
        }

        consumer.cancel()
        await consumer.value

        while center.removed < 2 { await Task.yield() }
        #expect(center.removed == center.added)
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsMountsAndUnmountsAndIgnoresNotificationsWithoutAVolume() async {
        let center = CountingCenter()
        let volume = URL(filePath: "/Volumes/Backup")
        let stream = VolumeEvents.stream(notificationCenter: center)

        post(NSWorkspace.didMountNotification, nil, to: center)
        post(NSWorkspace.didMountNotification, volume, to: center)
        post(NSWorkspace.didUnmountNotification, volume, to: center)
        var events: [VolumeEvent] = []
        for await event in stream {
            events.append(event)
            if events.count == 2 { break }
        }

        #expect(events == [.mounted(volume), .unmounted(volume)])
        #expect(events.map(\.volumeURL) == [volume, volume])
    }
}
#endif
