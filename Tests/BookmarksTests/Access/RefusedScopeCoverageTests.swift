@testable import Bookmarks
import BookmarksTesting
import Foundation
import Testing

/// A lease on a folder is reused for the items inside it. That only helps when the folder's
/// access was really granted: inside the App Sandbox, a start the system refused covers nothing.
@Suite("Covering leases: scopes that didn't start")
struct RefusedScopeCoverageTests {
    let file = URL(filePath: "/Users/me/Folder/File.txt")

    func registry(_ engine: FakeBookmarkEngine, ledger: ScopeLedger = ScopeLedger()) -> AccessRegistry<String> {
        AccessRegistry(engine: engine, ledger: ledger)
    }

    func folderLease(in registry: AccessRegistry<String>, engine: FakeBookmarkEngine, refused: Bool) -> AccessLease {
        engine.addItem(at: "/Users/me/Folder")
        if refused {
            engine.refuseAccess(to: "/Users/me/Folder")
        }
        return registry.lease(for: "folder", url: engine.grant("/Users/me/Folder", origin: .fileImporter).url)
    }

    @Test func aRefusedStartCoversNothingInTheSandbox() {
        let engine = Fixtures.engine()
        let registry = registry(engine)
        let folder = folderLease(in: registry, engine: engine, refused: true)

        #expect(!folder.didStartScope)
        #expect(folder.isActive)
        #expect(registry.lease(covering: file) == nil)
        #expect(registry.ledger.lease(covering: file) == nil)
        #expect(registry.activeLease(for: "folder") != nil, "the key's own lease is still shared")
        folder.end()
        #expect(engine.isBalanced)
    }

    @Test func aStartThatSucceededCovers() {
        let engine = Fixtures.engine()
        let registry = registry(engine)
        let folder = folderLease(in: registry, engine: engine, refused: false)

        let fromRegistry = registry.lease(covering: file)
        let fromLedger = registry.ledger.lease(covering: file)

        #expect(folder.didStartScope)
        #expect(fromRegistry?.url == folder.url)
        #expect(fromLedger?.url == folder.url)
        [fromRegistry, fromLedger, folder].forEach { $0?.end() }
        #expect(engine.isBalanced)
    }

    /// Outside the sandbox every start "fails" and every item is reachable anyway.
    @Test func outsideTheSandboxAStartThatReturnedFalseStillCovers() {
        let engine = Fixtures.engine(Fixtures.unsandboxedMac)
        let registry = registry(engine)
        let folder = folderLease(in: registry, engine: engine, refused: true)

        let covering = registry.lease(covering: file)

        #expect(!folder.didStartScope)
        #expect(covering?.url == folder.url)
        covering?.end()
        folder.end()
    }

    @Test func anItemTheAppAlreadyReachesCovers() async throws {
        let engine = Fixtures.engine()
        let service = Fixtures.service(engine)
        engine.addItem(at: "/Users/me/Folder")
        engine.makeAccessibleWithoutGrant("/Users/me/Folder")
        let folder = try await service.beginAccess(to: Grant(url: URL(filePath: "/Users/me/Folder"), origin: .alreadyAccessible))

        let covering = service.ledger.lease(covering: file)

        #expect(!folder.didStartScope, "nothing needed starting")
        #expect(covering != nil)
        covering?.end()
        folder.end()
        #expect(engine.calls.starts == 0)
    }

    @Test func aShallowerScopeThatStartedIsUsedInsteadOfADeeperRefusedOne() {
        let engine = Fixtures.engine()
        let registry = registry(engine)
        engine.addItem(at: "/Users/me")
        let home = registry.lease(for: "home", url: engine.grant("/Users/me", origin: .fileImporter).url)
        let folder = folderLease(in: registry, engine: engine, refused: true)

        let covering = registry.lease(covering: file)

        #expect(covering?.url == home.url)
        [covering, home, folder].forEach { $0?.end() }
        #expect(engine.isBalanced)
    }

    /// A store must not hand out a lease that grants nothing when one of its own bookmarks
    /// would grant access.
    @Test func aStoreResolvesItsOwnBookmarkInsteadOfJoiningARefusedScope() async throws {
        let harness = StoreHarness()
        try await harness.add("folder", "/Users/me/Folder")
        harness.engine.addItem(at: "/Users/me")
        harness.engine.refuseAccess(to: "/Users/me")
        let home = try await harness.store.service.beginAccess(to: harness.engine.grant("/Users/me", origin: .fileImporter))
        #expect(!home.didStartScope)

        let lease = try #require(try await harness.store.lease(covering: file))

        #expect(lease.url.path(percentEncoded: false) == "/Users/me/Folder/")
        #expect(lease.didStartScope)
        lease.end()
        home.end()
        #expect(harness.engine.isBalanced, "\(harness.engine.balanceReport)")
    }
}
