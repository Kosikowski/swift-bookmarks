import AppKit
import Bookmarks
import BookmarksUI
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// The SwiftUI modifiers with the system's own file importer, in a window of the running app.
/// Each test puts an open panel on screen for a moment and cancels it, so nothing is picked:
/// what a pick does is covered by the package's tests with a stand-in importer.
///
/// SwiftUI presents one importer per view. These check that the library's modifiers each
/// present anyway when several sit on the same view, next to a plain `fileImporter` applied
/// before them. `ImporterStructureTests` pins the SwiftUI behaviour this depends on.
@MainActor
@Suite("SwiftUI importers in the app", .serialized)
struct ImporterTests {
    typealias Store = BookmarkStore<String, NoMetadata>
    typealias Outcome = Result<BookmarkRecord<String, NoMetadata>?, BookmarkStoreError<String>>

    @MainActor
    @Observable
    final class Model {
        var firstKey: String?
        var secondKey: String?
        var importing = false
        var plainImporting = false
        var firstOutcomes: [Outcome] = []
        var secondOutcomes: [Outcome] = []
        var importerCancellations = 0
        var plainResults = 0
    }

    struct Content: View {
        @Bindable var model: Model
        let first: Store
        let second: Store

        var body: some View {
            // The app's own importer first: applied after the library's, it would hide them.
            Text("Importer tests")
                .frame(width: 320, height: 200)
                .fileImporter(isPresented: $model.plainImporting, allowedContentTypes: [.folder], allowsMultipleSelection: false) { _ in
                    model.plainResults += 1
                } onCancellation: {
                    model.plainResults += 1
                }
                .bookmarkRegrant(of: $model.firstKey, in: first, message: "First") { model.firstOutcomes.append($0) }
                .bookmarkRegrant(of: $model.secondKey, in: second, message: "Second") { model.secondOutcomes.append($0) }
                .bookmarkImporter(
                    isPresented: $model.importing,
                    configuration: .folder(message: "Importer"),
                    onGrants: { _ in },
                    onCancel: { model.importerCancellations += 1 }
                )
        }
    }

    let folder: SandboxFolder
    let first: Store
    let second: Store
    let model = Model()
    let window: NSWindow

    init() async throws {
        folder = try SandboxFolder()
        first = Store(persistence: InMemoryPersistence(), service: .hosted)
        second = Store(persistence: InMemoryPersistence(), service: .hosted)
        try await first.add(.reachable(try folder.folder("First/Item")), key: "a")
        try await second.add(.reachable(try folder.folder("Second/Item")), key: "b")
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Content(model: model, first: first, second: second))
        window.makeKeyAndOrderFront(nil)
    }

    func tearDown() {
        cancelPanel()
        window.close()
        folder.remove()
    }

    /// The open panel the window is showing, as a sheet.
    var panel: NSWindow? {
        window.attachedSheet ?? window.sheets.first
    }

    func cancelPanel() {
        guard let panel else { return }
        if let savePanel = panel as? NSSavePanel {
            savePanel.cancel(nil)
        } else {
            window.endSheet(panel, returnCode: .cancel)
        }
    }

    /// Waits until `condition` holds, failing the test after about ten seconds.
    func wait(_ what: Comment, until condition: @MainActor () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(condition(), what)
    }

    func waitForPanel(_ what: Comment) async {
        await wait(what) { panel != nil }
    }

    func waitForNoPanel(_ what: Comment) async {
        await wait(what) { panel == nil }
    }

    @Test(.timeLimit(.minutes(2)))
    func aRegrantPresentsThePanelAndCancellingReportsNoRecord() async throws {
        defer { tearDown() }

        model.firstKey = "a"
        await waitForPanel("the re-grant's panel is presented")
        cancelPanel()
        await wait("the cancellation is reported") { !model.firstOutcomes.isEmpty }

        #expect(try model.firstOutcomes.first?.get() == nil)
        #expect(model.firstKey == nil)
        await waitForNoPanel("the panel is gone")
        try? await Task.sleep(for: .seconds(1))
        #expect(model.firstOutcomes.count == 1, "a cancelled importer isn't also counted as abandoned")
    }

    /// Four importers on one view: two re-grants, the library's importer and a plain one.
    @Test(.timeLimit(.minutes(2)))
    func everyImporterOnTheSameViewPresents() async throws {
        defer { tearDown() }

        model.firstKey = "a"
        await waitForPanel("the first re-grant's panel is presented")
        cancelPanel()
        await wait("the first re-grant is reported") { !model.firstOutcomes.isEmpty }
        await waitForNoPanel("the first panel is gone")

        model.secondKey = "b"
        await waitForPanel("the second re-grant's panel is presented")
        cancelPanel()
        await wait("the second re-grant is reported") { !model.secondOutcomes.isEmpty }
        await waitForNoPanel("the second panel is gone")

        model.importing = true
        await waitForPanel("the importer's panel is presented")
        cancelPanel()
        await wait("the importer's cancellation is reported") { model.importerCancellations == 1 }
        await waitForNoPanel("the importer's panel is gone")
        #expect(!model.importing)

        model.plainImporting = true
        await waitForPanel("the plain importer's panel is presented")
        cancelPanel()
        await wait("the plain importer reports") { model.plainResults == 1 }

        #expect(try model.secondOutcomes.first?.get() == nil)
        #expect(model.secondKey == nil)
    }

    /// The panel is left for the user to close, because closing it from code would stop the
    /// importer presenting again (`ImporterStructureTests`). What it reports is dropped.
    @Test(.timeLimit(.minutes(2)))
    func clearingTheKeyLeavesThePanelAndTheSameKeyPresentsAgainAfterwards() async throws {
        defer { tearDown() }
        let original = try await first.record("a")

        model.firstKey = "a"
        await waitForPanel("the re-grant's panel is presented")
        model.firstKey = nil
        try? await Task.sleep(for: .seconds(1))
        #expect(panel != nil, "the panel is not closed from code")

        cancelPanel()
        await waitForNoPanel("the user closes the panel")
        try? await Task.sleep(for: .seconds(1))
        #expect(model.firstOutcomes.isEmpty, "the caller gave up, so nothing is reported")
        #expect(try await first.record("a") == original)

        model.firstKey = "a"
        await waitForPanel("the same key presents again")
        cancelPanel()
        await wait("the cancellation is reported") { !model.firstOutcomes.isEmpty }
        #expect(model.firstOutcomes.count == 1)
        #expect(model.firstKey == nil)
    }

    /// Several rounds through the same importer, as an app that re-grants more than once does.
    @Test(.timeLimit(.minutes(2)))
    func theSameRegrantPresentsEveryTime() async throws {
        defer { tearDown() }

        for round in 1...3 {
            model.firstKey = "a"
            await waitForPanel("the panel is presented in round \(round)")
            cancelPanel()
            await wait("round \(round) is reported") { model.firstOutcomes.count == round }
            await waitForNoPanel("the panel is gone in round \(round)")
        }

        #expect(model.firstOutcomes.count == 3)
    }

    @Test(.timeLimit(.minutes(2)))
    func anUnknownKeyFailsWithoutAPanel() async {
        defer { tearDown() }

        model.firstKey = "missing"
        await wait("the failure is reported") { !model.firstOutcomes.isEmpty }

        guard case .failure(.notFound("missing")) = model.firstOutcomes.first else {
            Issue.record("Expected notFound, got \(String(describing: model.firstOutcomes.first))")
            return
        }
        #expect(panel == nil)
        #expect(model.firstKey == nil)
    }
}
