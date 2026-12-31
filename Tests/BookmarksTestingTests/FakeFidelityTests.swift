import Bookmarks
import BookmarksTesting
import Foundation
import Testing

/// Where the fake was more forgiving than the system, a test written against it passed for an
/// app that fails for real. Each of these pins one rule the App Sandbox has.
@Suite("FakeBookmarkEngine: what the sandbox refuses")
struct FakeFidelityTests {
    let engine = FakeBookmarkEngine(environment: .sandboxedMac)
    let unsandboxed = FakeBookmarkEngine(environment: SandboxEnvironment(platform: .macOS, isSandboxed: false))

    func code(_ body: () throws -> Void) -> Int? {
        do {
            try body()
            return nil
        } catch {
            return (error as NSError).code
        }
    }

    /// A bookmark to a new, reachable file at `path`.
    func bookmark(_ path: String, options: URL.BookmarkCreationOptions, document: String? = nil, in engine: FakeBookmarkEngine? = nil) throws -> BookmarkData {
        let engine = engine ?? self.engine
        engine.addItem(at: path, isDirectory: false)
        engine.makeAccessibleWithoutGrant(path)
        return try engine.makeBookmark(for: URL(filePath: path), options: options, includingResourceValuesFor: [], relativeTo: document.map { URL(filePath: $0) })
    }

    @Suite("Bookmarks that carry no scope")
    struct Unscoped {
        let base = FakeFidelityTests()
        var engine: FakeBookmarkEngine { base.engine }

        @Test(arguments: [URL.BookmarkCreationOptions.withoutImplicitSecurityScope, .suitableForBookmarkFile])
        func resolvingOneGivesAURLThatAccessCantStartOn(_ options: URL.BookmarkCreationOptions) throws {
            let data = try base.bookmark("/Container/File.txt", options: options)

            let url = try engine.resolve(data, options: [], relativeTo: nil).url

            #expect(!engine.startAccessing(url))
            #expect(engine.outstandingAccess.isEmpty)
            #expect(engine.startsOnUnissuedURLs.isEmpty, "the engine gave the URL out, so the start is no mistake")
            #expect(engine.isClean)
        }

        @Test func aScopedBookmarkStillGivesAURLThatStarts() throws {
            let data = try base.bookmark("/f", options: [.scope])

            let url = try engine.resolve(data, options: [.scope], relativeTo: nil).url

            #expect(engine.startAccessing(url))
            engine.stopAccessing(url)
            #expect(engine.isClean)
        }

        @Test func anImplicitBookmarkStillGivesAURLThatStarts() throws {
            let ios = FakeBookmarkEngine(environment: SandboxEnvironment(platform: .iOS, isSandboxed: true))
            let data = try base.bookmark("/f", options: [], in: ios)

            let url = try ios.resolve(data, options: [.withoutImplicitStartAccessing], relativeTo: nil).url

            #expect(ios.startAccessing(url))
            ios.stopAccessing(url)
            #expect(ios.isBalanced)
        }

        /// What an app sees: a lease on a reference bookmark starts nothing, as for real.
        @Test func aLeaseOnAReferenceBookmarkStartsNothing() async throws {
            let service = BookmarkService(engine: engine, ledger: ScopeLedger())
            engine.addItem(at: "/Users/me/Folder")
            engine.makeAccessibleWithoutGrant("/Users/me/Folder")
            let data = try await service.adopt(Grant(url: URL(filePath: "/Users/me/Folder"), origin: .alreadyAccessible), kind: .reference).data

            let resolved = try await service.resolve(data, kind: .reference)
            let lease = resolved.beginAccess()

            #expect(!lease.didStartScope)
            #expect(!engine.isAccessing("/Users/me/Folder"))
            lease.end()
            #expect(engine.calls.stops == 0, "nothing was started, so nothing is stopped")
            #expect(engine.isClean, "\(engine.balanceReport)")
        }

        /// Documented on the engine: it knows paths, so a grant for the same path covers the URL.
        @Test func aPathAGrantGaveOutStillStarts() throws {
            let data = try base.bookmark("/f", options: [.withoutImplicitSecurityScope])
            _ = engine.grant("/f", origin: .fileImporter)

            let url = try engine.resolve(data, options: [], relativeTo: nil).url

            #expect(engine.startAccessing(url))
            engine.stopAccessing(url)
        }
    }

    @Suite("Starts on URLs the engine never gave out")
    struct UnissuedStarts {
        let base = FakeFidelityTests()
        var engine: FakeBookmarkEngine { base.engine }

        @Test func leaveAccessBalancedButNotClean() {
            engine.addItem(at: "/Users/me/Stored")

            #expect(!engine.startAccessing(URL(filePath: "/Users/me/Stored")))

            #expect(engine.isBalanced)
            #expect(!engine.isClean)
            #expect(!engine.balanceReport.isClean)
            #expect(engine.startsOnUnissuedURLs == ["/Users/me/Stored"])
        }

        @Test func aFreshEngineIsClean() {
            #expect(engine.isClean)
            #expect(engine.balanceReport.isClean)
        }

        @Test func anOutstandingStartIsNotCleanEither() {
            engine.addItem(at: "/f")
            let grant = engine.grant("/f", origin: .openPanel)

            withExtendedLifetime(grant) {
                #expect(!engine.isBalanced)
                #expect(!engine.isClean)
            }
        }
    }

    @Suite("Replacing an item")
    struct Replacing {
        let base = FakeFidelityTests()
        var engine: FakeBookmarkEngine { base.engine }

        func replace(_ path: String, in engine: FakeBookmarkEngine) -> Int? {
            base.code { try engine.replaceItem(at: URL(filePath: path)) { url in try Data("x".utf8).write(to: url) } }
        }

        @Test func needsAccessInTheSandbox() {
            engine.addItem(at: "/Users/me/Report.pages", isDirectory: false)

            #expect(replace("/Users/me/Report.pages", in: engine) == NSFileWriteNoPermissionError)
            #expect(engine.calls.replacements == 1)
        }

        @Test func worksWithAccessToTheItemOrAFolderAboveIt() {
            engine.addItem(at: "/Users/me/Docs/Report.pages", isDirectory: false)
            engine.addItem(at: "/Users/me/Other/Notes.txt", isDirectory: false)
            engine.makeAccessibleWithoutGrant("/Users/me/Docs")
            let grant = engine.grant("/Users/me/Other/Notes.txt", origin: .openPanel)

            #expect(replace("/Users/me/Docs/Report.pages", in: engine) == nil)
            #expect(replace("/Users/me/Other/Notes.txt", in: engine) == nil)
            engine.stopAccessing(grant.url)
        }

        @Test func needsNoAccessOutsideTheSandbox() {
            base.unsandboxed.addItem(at: "/Users/me/Report.pages", isDirectory: false)

            #expect(replace("/Users/me/Report.pages", in: base.unsandboxed) == nil)
        }

        @Test func aMissingItemIsReportedBeforeMissingAccess() {
            #expect(replace("/Users/me/Gone.pages", in: engine) == NSFileNoSuchFileError)
        }

        /// What an app sees through the library.
        @Test func aDocumentTheAppDoesNotHoldIsDenied() async {
            engine.addItem(at: "/Users/me/Report.pages", isDirectory: false)
            let documents = BookmarkService(engine: engine, ledger: ScopeLedger()).documents(anchoredOn: URL(filePath: "/Users/me/Report.pages"))

            let error = await #expect(throws: BookmarkError.self) { try await documents.replaceDocument(with: Data("x".utf8)) }

            #expect(error?.failure == .denied)
        }
    }

    @Suite("Alias files")
    struct Aliases {
        let base = FakeFidelityTests()
        var engine: FakeBookmarkEngine { base.engine }

        @Test func writingNeedsAccessToTheDestination() throws {
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile])

            #expect(base.code { try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias")) } == NSFileWriteNoPermissionError)
            #expect(!engine.containsItem(at: "/Desktop/alias"))

            engine.makeAccessibleWithoutGrant("/Desktop")
            #expect(base.code { try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias")) } == nil)
        }

        @Test func readingNeedsAccessToTheFile() throws {
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile])
            let folder = engine.grant("/Desktop", origin: .fileImporter)
            engine.addItem(at: "/Desktop")
            #expect(engine.startAccessing(folder.url))
            try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias"))
            engine.stopAccessing(folder.url)

            #expect(base.code { _ = try engine.aliasFileData(at: URL(filePath: "/Desktop/alias")) } == NSFileReadNoPermissionError)
            #expect(engine.startAccessing(folder.url))
            #expect(try engine.aliasFileData(at: URL(filePath: "/Desktop/alias")) == alias)
            engine.stopAccessing(folder.url)
        }

        @Test func neitherNeedsAccessOutsideTheSandbox() throws {
            let engine = base.unsandboxed
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile], in: engine)

            try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias"))

            #expect(try engine.aliasFileData(at: URL(filePath: "/Desktop/alias")) == alias)
        }

        @Test func anAliasFollowsItsFileWhenMoved() throws {
            let engine = base.unsandboxed
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile], in: engine)
            try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias"))

            #expect(engine.moveItem(from: "/Desktop", to: "/Documents"))

            #expect(try engine.aliasFileData(at: URL(filePath: "/Documents/alias")) == alias)
            #expect(throws: CocoaError.self) { try engine.aliasFileData(at: URL(filePath: "/Desktop/alias")) }
        }

        @Test func aRemovedAliasDoesNotComeBackWithANewFileAtItsPath() throws {
            let engine = base.unsandboxed
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile], in: engine)
            try engine.writeAliasFile(alias, to: URL(filePath: "/Desktop/alias"))

            #expect(engine.removeItem(at: "/Desktop"))
            engine.addItem(at: "/Desktop/alias", isDirectory: false)

            #expect(throws: CocoaError.self) { try engine.aliasFileData(at: URL(filePath: "/Desktop/alias")) }
        }

        @Test func aReplacedAliasFileIsNoLongerAnAlias() throws {
            let engine = base.unsandboxed
            let alias = try base.bookmark("/target", options: [.suitableForBookmarkFile], in: engine)
            try engine.writeAliasFile(alias, to: URL(filePath: "/alias"))

            engine.replaceItem(at: "/alias")

            #expect(throws: CocoaError.self) { try engine.aliasFileData(at: URL(filePath: "/alias")) }
        }
    }

    @Suite("Document-scoped bookmarks")
    struct DocumentScoped {
        let base = FakeFidelityTests()
        var engine: FakeBookmarkEngine { base.engine }

        init() {
            base.engine.addItem(at: "/doc", isDirectory: false)
        }

        @Test func creatingNeedsAccessToTheDocument() throws {
            // 256, as the system answers: scripts/probe-document-anchor-access.sh.
            #expect(base.code { _ = try base.bookmark("/a", options: [.scope], document: "/doc") } == NSFileReadUnknownError)

            engine.makeAccessibleWithoutGrant("/doc")
            _ = try base.bookmark("/a", options: [.scope], document: "/doc")
        }

        @Test func resolvingNeedsAccessToTheDocument() throws {
            let opened = engine.grant("/doc", origin: .openPanel)
            let data = try base.bookmark("/a", options: [.scope], document: "/doc")
            engine.stopAccessing(opened.url)

            #expect(base.code { _ = try engine.resolve(data, options: [.scope], relativeTo: URL(filePath: "/doc")) } == NSFileReadUnknownError)
            #expect(engine.startAccessing(opened.url))
            _ = try engine.resolve(data, options: [.scope], relativeTo: URL(filePath: "/doc"))
            engine.stopAccessing(opened.url)
        }

        @Test func aMissingDocumentIsReportedBeforeMissingAccess() throws {
            engine.makeAccessibleWithoutGrant("/doc")
            let data = try base.bookmark("/a", options: [.scope], document: "/doc")
            engine.removeItem(at: "/doc")

            #expect(base.code { _ = try engine.resolve(data, options: [.scope], relativeTo: URL(filePath: "/doc")) } == NSFileNoSuchFileError)
        }

        @Test func outsideTheSandboxTheDocumentNeedsNoAccess() throws {
            let engine = base.unsandboxed
            engine.addItem(at: "/doc", isDirectory: false)
            engine.addItem(at: "/a", isDirectory: false)

            let data = try engine.makeBookmark(for: URL(filePath: "/a"), options: [.scope], includingResourceValuesFor: [], relativeTo: URL(filePath: "/doc"))

            _ = try engine.resolve(data, options: [.scope], relativeTo: URL(filePath: "/doc"))
        }

        @Test func targetsInTheAppContainerAreRefused() {
            engine.makeAccessibleWithoutGrant("/doc")
            engine.makeAppContainer(at: "/Container")
            engine.addItem(at: "/Container/Documents/image.png", isDirectory: false)

            let code = base.code {
                _ = try engine.makeBookmark(for: URL(filePath: "/Container/Documents/image.png"), options: [.scope], includingResourceValuesFor: [], relativeTo: URL(filePath: "/doc"))
            }

            #expect(code == NSFileReadNoPermissionError)
        }

        @Test func theContainerIsOtherwiseReachableWithoutAGrant() throws {
            engine.makeAppContainer(at: "/Container")
            engine.addItem(at: "/Container/Documents/image.png", isDirectory: false)

            _ = try engine.makeBookmark(for: URL(filePath: "/Container/Documents/image.png"), options: [.scope], includingResourceValuesFor: [], relativeTo: nil)
            #expect(base.code { try engine.replaceItem(at: URL(filePath: "/Container/Documents/image.png")) { try Data("x".utf8).write(to: $0) } } == nil)
        }

        @Test func targetsReachedThroughAnEntitlementAreAccepted() throws {
            engine.makeAccessibleWithoutGrant("/doc")
            engine.makeAccessibleWithoutGrant("/Downloads")
            engine.addItem(at: "/Downloads/image.png", isDirectory: false)

            _ = try engine.makeBookmark(for: URL(filePath: "/Downloads/image.png"), options: [.scope], includingResourceValuesFor: [], relativeTo: URL(filePath: "/doc"))
        }

        /// What an app sees through the library, as the system showed it: `.denied` both ways.
        @Test func anAnchorTheAppCantReachIsDeniedForCreatingAndResolving() async throws {
            let service = BookmarkService(engine: engine, ledger: ScopeLedger())
            engine.addItem(at: "/target.png", isDirectory: false)
            engine.makeAccessibleWithoutGrant("/target.png")
            let documents = service.documents(anchoredOn: URL(filePath: "/doc"))

            let createError = await #expect(throws: BookmarkError.self) {
                try await documents.create(for: Grant(url: URL(filePath: "/target.png"), origin: .alreadyAccessible))
            }
            let opened = engine.grant("/doc", origin: .openPanel)
            let data = try await documents.create(for: Grant(url: URL(filePath: "/target.png"), origin: .alreadyAccessible))
            engine.stopAccessing(opened.url)
            let resolveError = await #expect(throws: BookmarkError.self) { try await documents.resolve(data) }

            #expect(createError?.failure == .denied)
            #expect(resolveError?.failure == .denied)
            #expect((createError?.underlying as NSError?)?.code == NSFileReadUnknownError)
            #expect((resolveError?.underlying as NSError?)?.code == NSFileReadUnknownError)
        }

        /// What an app sees through the library.
        @Test func aContainerTargetIsDenied() async {
            engine.makeAccessibleWithoutGrant("/doc")
            engine.makeAppContainer(at: "/Container")
            engine.addItem(at: "/Container/image.png", isDirectory: false)
            let documents = BookmarkService(engine: engine, ledger: ScopeLedger()).documents(anchoredOn: URL(filePath: "/doc"))

            let error = await #expect(throws: BookmarkError.self) {
                try await documents.create(for: engine.grant("/Container/image.png", origin: .fileImporter))
            }

            #expect(error?.failure == .denied)
            #expect(engine.isBalanced, "\(engine.balanceReport)")
        }
    }

    @Suite("Paths that aren't there")
    struct MissingPaths {
        let engine = FakeBookmarkEngine(environment: .sandboxedMac)

        @Test func movingReportsWhetherAnythingMoved() {
            engine.addItem(at: "/Users/me/A")

            #expect(!engine.moveItem(from: "/Users/me/Typo", to: "/Users/me/B"))
            #expect(!engine.containsItem(at: "/Users/me/B"))
            #expect(engine.moveItem(from: "/Users/me/A", to: "/Users/me/B"))
            #expect(engine.containsItem(at: "/Users/me/B"))
        }

        @Test func removingReportsWhetherAnythingWasThere() {
            engine.addItem(at: "/Users/me/A/inside")

            #expect(!engine.removeItem(at: "/Users/me/Typo"))
            #expect(engine.removeItem(at: "/Users/me/A"))
            #expect(!engine.containsItem(at: "/Users/me/A/inside"))
            #expect(!engine.removeItem(at: "/Users/me/A"))
        }

        @Test func aMountedVolumeHasARootWhoseIdentityNamesIt() {
            engine.mountVolume(at: "/Volumes/Backup")
            engine.mountVolume(at: "/Volumes/Other")

            let backup = engine.fileIdentity(of: URL(filePath: "/Volumes/Backup"))
            let other = engine.fileIdentity(of: URL(filePath: "/Volumes/Other"))

            #expect(engine.containsItem(at: "/Volumes/Backup"))
            #expect(backup != nil)
            #expect(backup?.volumeUUID != other?.volumeUUID)
            engine.unmountVolume(at: "/Volumes/Backup")
            #expect(engine.fileIdentity(of: URL(filePath: "/Volumes/Backup")) == nil)
        }

        @Test func theRootIsNeverRemoved() {
            #expect(!engine.removeItem(at: "/"))
            #expect(engine.containsItem(at: "/"))
        }
    }
}
