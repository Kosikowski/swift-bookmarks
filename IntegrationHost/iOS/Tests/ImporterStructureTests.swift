import Bookmarks
import BookmarksUI
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers

/// The SwiftUI modifiers with the system's document picker, on iOS: which of several file
/// importers in one view present, and that the library's re-grant modifier presents one.
///
/// The Mac's counterparts are `ImporterStructureTests` and `ImporterTests` in `Tests`. A test
/// can't tap Cancel in the picker, which runs in another process, so each case uses a new
/// window and asks whether one importer presents; what picking and cancelling do is covered
/// by the package's tests with a stand-in importer.
@MainActor
@Suite("SwiftUI importers on iOS", .serialized)
struct ImporterStructureTests {
    @MainActor
    @Observable
    final class Flags {
        var first = false
        var second = false
        var key: String?
        var outcomes: [Result<BookmarkRecord<String, NoMetadata>?, BookmarkStoreError<String>>] = []
    }

    enum Structure: String, Sendable {
        case sameView, twoBackgrounds, plainThenBackground, backgroundThenPlain
        case twoLibraryImporters, plainThenLibrary, libraryThenPlain
    }

    struct Content: View {
        let structure: Structure
        @Bindable var flags: Flags

        var body: some View {
            let base = Text(structure.rawValue).frame(width: 300, height: 150)
            switch structure {
            case .sameView:
                base.plainImporter($flags.first).plainImporter($flags.second)
            case .twoBackgrounds:
                base.background(Color.clear.plainImporter($flags.first)).background(Color.clear.plainImporter($flags.second))
            case .plainThenBackground:
                base.plainImporter($flags.first).background(Color.clear.plainImporter($flags.second))
            case .backgroundThenPlain:
                base.background(Color.clear.plainImporter($flags.first)).plainImporter($flags.second)
            case .twoLibraryImporters:
                base.libraryImporter($flags.first).libraryImporter($flags.second)
            case .plainThenLibrary:
                base.plainImporter($flags.first).libraryImporter($flags.second)
            case .libraryThenPlain:
                base.libraryImporter($flags.first).plainImporter($flags.second)
            }
        }
    }

    struct Regranting: View {
        @Bindable var flags: Flags
        let store: BookmarkStore<String, NoMetadata>
        let other: BookmarkStore<String, NoMetadata>

        var body: some View {
            Text("Regrant").frame(width: 300, height: 150)
                .bookmarkRegrant(of: $flags.key, in: store) { flags.outcomes.append($0) }
                // A second one on the same view, outside the first, which must not hide it.
                .bookmarkRegrant(of: .constant(nil), in: other)
        }
    }

    /// Shows `view` in a new window of the app and reports whether `show` makes it present
    /// something. The window and whatever it presented are gone afterwards.
    func presents(_ view: some View, when show: @MainActor () -> Void) async throws -> Bool {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIHostingController(rootView: view)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            root.presentedViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        try? await Task.sleep(for: .milliseconds(500))

        show()
        for _ in 0..<150 where root.presentedViewController == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return root.presentedViewController != nil
    }

    func presentations(of structure: Structure) async throws -> (first: Bool, second: Bool) {
        let flags = Flags()
        let first = try await presents(Content(structure: structure, flags: flags)) { flags.first = true }
        let others = Flags()
        let second = try await presents(Content(structure: structure, flags: others)) { others.second = true }
        return (first, second)
    }

    @Test(.timeLimit(.minutes(2)))
    func onTheSameViewOnlyTheOuterOnePresents() async throws {
        let result = try await presentations(of: .sameView)

        #expect(!result.first)
        #expect(result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func inBackgroundsOfTheirOwnBothPresent() async throws {
        let result = try await presentations(of: .twoBackgrounds)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedFirstLeavesABackgroundOneWorking() async throws {
        let result = try await presentations(of: .plainThenBackground)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedAfterHidesTheOnesInside() async throws {
        let result = try await presentations(of: .backgroundThenPlain)

        #expect(!result.first, "the plain importer hides importers inside the view it's attached to")
        #expect(result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func twoOfTheLibrarysImportersOnOneViewBothPresent() async throws {
        let result = try await presentations(of: .twoLibraryImporters)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func theLibrarysImporterWorksAfterAPlainOne() async throws {
        let result = try await presentations(of: .plainThenLibrary)

        #expect(result.first && result.second)
    }

    /// The limit the modifiers' documentation states.
    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedAfterTheLibrarysHidesIt() async throws {
        let result = try await presentations(of: .libraryThenPlain)

        #expect(!result.first)
        #expect(result.second)
    }

    func stores() async throws -> (store: BookmarkStore<String, NoMetadata>, other: BookmarkStore<String, NoMetadata>, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "swift-bookmarks-host-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = BookmarkStore<String, NoMetadata>(persistence: InMemoryPersistence(), service: BookmarkService(ledger: ScopeLedger()))
        let other = BookmarkStore<String, NoMetadata>(persistence: InMemoryPersistence(), service: BookmarkService(ledger: ScopeLedger()))
        try await store.add(Grant(url: folder, origin: .alreadyAccessible), key: "a")
        return (store, other, folder)
    }

    @Test(.timeLimit(.minutes(2)))
    func aRegrantPresentsThePickerForAStoredKey() async throws {
        let (store, other, folder) = try await stores()
        defer { try? FileManager.default.removeItem(at: folder) }
        let flags = Flags()

        let presented = try await presents(Regranting(flags: flags, store: store, other: other)) { flags.key = "a" }

        #expect(presented)
        #expect(flags.outcomes.isEmpty, "nothing is reported while the picker is up")
        #expect(flags.key == "a")
    }

    @Test(.timeLimit(.minutes(2)))
    func aRegrantForAnUnknownKeyFailsWithoutAPicker() async throws {
        let (store, other, folder) = try await stores()
        defer { try? FileManager.default.removeItem(at: folder) }
        let flags = Flags()

        let presented = try await presents(Regranting(flags: flags, store: store, other: other)) { flags.key = "missing" }

        #expect(!presented)
        guard case .failure(.notFound("missing")) = flags.outcomes.first else {
            Issue.record("Expected notFound, got \(String(describing: flags.outcomes.first))")
            return
        }
        #expect(flags.key == nil)
    }
}

private extension View {
    func plainImporter(_ isPresented: Binding<Bool>) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder], allowsMultipleSelection: false) { _ in } onCancellation: {}
    }

    func libraryImporter(_ isPresented: Binding<Bool>) -> some View {
        bookmarkImporter(isPresented: isPresented, configuration: .folder(), onGrants: { _ in })
    }
}
