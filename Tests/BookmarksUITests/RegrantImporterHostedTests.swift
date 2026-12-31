#if os(macOS)
import AppKit
@testable import BookmarksUI
import BookmarksTesting
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// The re-grant modifier running in a real SwiftUI view, in a window, with a stand-in for the
/// system's importer: the tests do what SwiftUI does when the user picks, cancels, or the
/// importer goes away, and check what the app is told.
@MainActor
@Suite("bookmarkRegrant in a view", .serialized)
struct RegrantImporterHostedTests {
    typealias Store = BookmarkStore<String, NoMetadata>
    typealias Outcome = Result<BookmarkRecord<String, NoMetadata>?, BookmarkStoreError<String>>

    /// What the stand-in importer was last given by the modifier.
    @MainActor
    final class ImporterProbe {
        var isPresented: Binding<Bool>?
        var configuration: PickerConfiguration?
        var callbacks: ImporterCallbacks?
        /// How often the importer went from hidden to presented.
        var presentations = 0
        private var wasPresented = false

        func update(_ isPresented: Binding<Bool>, _ configuration: PickerConfiguration, _ callbacks: ImporterCallbacks) {
            self.isPresented = isPresented
            self.configuration = configuration
            self.callbacks = callbacks
            if isPresented.wrappedValue, !wasPresented { presentations += 1 }
            wasPresented = isPresented.wrappedValue
        }

        var isShowing: Bool { isPresented?.wrappedValue ?? false }

        /// SwiftUI dismisses the importer, then reports.
        func userPicks(_ grants: [Grant]) {
            isPresented?.wrappedValue = false
            callbacks?.onGrants(grants)
        }

        func userCancels() {
            isPresented?.wrappedValue = false
            callbacks?.onCancel()
        }

        func importerFails(_ error: any Error) {
            isPresented?.wrappedValue = false
            callbacks?.onFailure(error)
        }

        /// The importer goes away and nothing is reported, as when its view is removed.
        func goesAwaySilently() {
            isPresented?.wrappedValue = false
        }
    }

    struct StubImporter: ViewModifier {
        @Binding var isPresented: Bool
        let configuration: PickerConfiguration
        let callbacks: ImporterCallbacks
        let probe: ImporterProbe

        func body(content: Content) -> some View {
            probe.update($isPresented, configuration, callbacks)
            // SwiftUI doesn't evaluate the body of a modifier that returns its content
            // untouched, so this one adds something, as a real importer does.
            return content.background(Color.clear)
        }
    }

    @MainActor
    @Observable
    final class Model {
        var key: String?
        var outcomes: [Outcome] = []
    }

    struct Regranting: ViewModifier {
        @Bindable var model: Model
        let store: Store
        let probe: ImporterProbe

        func body(content: Content) -> some View {
            content.modifier(RegrantImporter(
                key: $model.key,
                store: store,
                request: RegrantRequestOptions(message: "Find it", prompt: nil, fileTypes: [.item]),
                reportGracePeriod: RegrantImporterHostedTests.gracePeriod,
                onCompletion: { model.outcomes.append($0) },
                importer: { StubImporter(isPresented: $0, configuration: $1, callbacks: $2, probe: probe) }
            ))
        }
    }

    static let gracePeriod: Duration = .milliseconds(60)

    let engine = FakeBookmarkEngine(environment: SandboxEnvironment(platform: .macOS, isSandboxed: true))
    let store: Store
    let model = Model()
    let probe = ImporterProbe()
    let window: NSWindow

    init() async throws {
        store = BookmarkStore(persistence: InMemoryPersistence(), service: BookmarkService(engine: engine, ledger: ScopeLedger()))
        engine.addItem(at: "/Users/me/Projects/A")
        try await store.add(engine.grant("/Users/me/Projects/A", origin: .openPanel), key: "a")
        window = Self.host(Color.clear.frame(width: 20, height: 20).modifier(Regranting(model: model, store: store, probe: probe)))
    }

    /// A window that is laid out, so its views appear and their tasks run, but stays off screen.
    static func host(_ view: some View) -> NSWindow {
        // A test runner has no application object until one is asked for, and without one
        // hosted views appear but never update.
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        return window
    }

    /// Lets SwiftUI and the tasks it started run for a moment.
    func turnTheRunLoop() async {
        try? await Task.sleep(for: .milliseconds(5))
    }

    /// Waits until `condition` holds, failing the test after about five seconds.
    func wait(_ what: Comment, until condition: @MainActor () -> Bool) async {
        for _ in 0..<500 where !condition() {
            await turnTheRunLoop()
        }
        #expect(condition(), what)
    }

    /// Long enough for an importer that reported nothing to be counted as abandoned.
    func pastTheGracePeriod() async {
        let end = ContinuousClock.now + Self.gracePeriod * 4
        while ContinuousClock.now < end {
            await turnTheRunLoop()
        }
    }

    func present(_ key: String = "a") async {
        model.key = key
        await wait("the importer presents") { probe.isShowing }
    }

    func newGrant(_ path: String = "/Users/me/Projects/New") -> Grant {
        engine.addItem(at: path)
        return engine.grant(path, origin: .fileImporter)
    }

    @Test(.timeLimit(.minutes(1)))
    func settingTheKeyPresentsTheImporterWhereTheItemWas() async {
        defer { window.close() }
        #expect(!probe.isShowing)

        await present()

        #expect(probe.presentations == 1)
        #expect(probe.configuration?.directoryURL?.path(percentEncoded: false) == "/Users/me/Projects/")
        #expect(probe.configuration?.message == "Find it")
        #expect(model.key == "a")
        #expect(model.outcomes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickRegrantsClearsTheKeyAndReportsOnce() async throws {
        defer { window.close() }
        await present()

        probe.userPicks([newGrant()])
        await wait("the re-grant completes") { !model.outcomes.isEmpty }
        await pastTheGracePeriod()

        #expect(model.outcomes.count == 1)
        #expect(try model.outcomes.first?.get()?.lastKnownPath == "/Users/me/Projects/New")
        #expect(model.key == nil)
        #expect(!probe.isShowing)
        #expect(try await store.record("a")?.lastKnownPath == "/Users/me/Projects/New")
        #expect(engine.isBalanced, "\(engine.balanceReport)")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingClearsTheKeyAndReportsNoRecordOnce() async throws {
        defer { window.close() }
        await present()

        probe.userCancels()
        await wait("the cancellation is reported") { !model.outcomes.isEmpty }
        await pastTheGracePeriod()

        #expect(model.outcomes.count == 1, "the cancellation isn't also counted as an abandoned importer")
        #expect(try model.outcomes.first?.get() == nil)
        #expect(model.key == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anImporterFailureIsReportedOnce() async {
        defer { window.close() }
        await present()

        probe.importerFails(CocoaError(.fileReadNoPermission))
        await wait("the failure is reported") { !model.outcomes.isEmpty }
        await pastTheGracePeriod()

        #expect(model.outcomes.count == 1)
        guard case .failure(.bookmark(let error)) = model.outcomes.first else {
            Issue.record("Expected a bookmark failure, got \(String(describing: model.outcomes.first))")
            return
        }
        #expect(error.failure == .other(domain: NSCocoaErrorDomain, code: CocoaError.fileReadNoPermission.rawValue))
        #expect(model.key == nil)
    }

    /// Without this the key stayed set, and setting the same key again did nothing.
    @Test(.timeLimit(.minutes(1)))
    func anImporterThatGoesAwaySilentlyCountsAsCancelledAndCanBePresentedAgain() async throws {
        defer { window.close() }
        await present()

        probe.goesAwaySilently()
        await wait("the abandoned importer is reported") { !model.outcomes.isEmpty }

        #expect(try model.outcomes.first?.get() == nil)
        #expect(model.key == nil)

        await present()
        #expect(probe.presentations == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingIsReportedBeforeTheGracePeriodEnds() async {
        defer { window.close() }
        await present()

        probe.goesAwaySilently()
        await turnTheRunLoop()

        #expect(model.outcomes.isEmpty, "a pick or a cancellation may still arrive")
        await wait("the abandoned importer is reported") { !model.outcomes.isEmpty }
    }

    /// SwiftUI can't close an importer from code without breaking it, so it's left for the
    /// user to close, and what it reports is dropped.
    @Test(.timeLimit(.minutes(1)))
    func clearingTheKeyLeavesTheImporterUpAndReportsNothing() async throws {
        defer { window.close() }
        let original = try await store.record("a")
        await present()

        model.key = nil
        await pastTheGracePeriod()

        #expect(probe.isShowing, "the importer's binding is never set to false from code")
        #expect(model.outcomes.isEmpty)

        probe.userCancels()
        await pastTheGracePeriod()

        #expect(model.outcomes.isEmpty, "the caller gave up, so the cancellation isn't reported")
        #expect(model.key == nil)
        #expect(try await store.record("a") == original)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPickAfterTheKeyWasClearedIsGivenUp() async throws {
        defer { window.close() }
        let original = try await store.record("a")
        await present()
        model.key = nil
        await pastTheGracePeriod()
        let late = newGrant()

        probe.userPicks([late])
        await wait("the late grant is given up") { late.isConsumed }
        await pastTheGracePeriod()

        #expect(model.outcomes.isEmpty)
        #expect(try await store.record("a") == original)
        #expect(engine.isBalanced, "\(engine.balanceReport)")
    }

    @Test(.timeLimit(.minutes(1)))
    func anImporterThatWasGivenUpGoingAwaySilentlyReportsNothing() async {
        defer { window.close() }
        await present()
        model.key = nil
        await pastTheGracePeriod()

        probe.goesAwaySilently()
        await pastTheGracePeriod()

        #expect(model.outcomes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSameKeyCanBeRegrantedAfterItWasClearedAndTheImporterClosed() async throws {
        defer { window.close() }
        await present()
        model.key = nil
        await pastTheGracePeriod()
        probe.userCancels()
        await pastTheGracePeriod()

        await present()
        probe.userPicks([newGrant()])
        await wait("the re-grant completes") { !model.outcomes.isEmpty }

        #expect(probe.presentations == 2)
        #expect(try model.outcomes.first?.get()?.lastKnownPath == "/Users/me/Projects/New")
    }

    @Test(.timeLimit(.minutes(1)))
    func settingTheKeyAgainWhileTheImporterIsStillUpTakesItBack() async throws {
        defer { window.close() }
        await present()
        model.key = nil
        await pastTheGracePeriod()

        model.key = "a"
        await pastTheGracePeriod()
        probe.userPicks([newGrant()])
        await wait("the re-grant completes") { !model.outcomes.isEmpty }

        #expect(probe.presentations == 1, "the importer that was up is used")
        #expect(try model.outcomes.first?.get()?.lastKnownPath == "/Users/me/Projects/New")
        #expect(model.key == nil)
    }

    /// A key without a record, set while an importer is up for another key.
    @Test(.timeLimit(.minutes(1)))
    func aKeyWithoutARecordReportsItsFailureAndGivesTheImporterUp() async throws {
        defer { window.close() }
        let original = try await store.record("a")
        await present()

        model.key = "missing"
        await wait("the failure is reported") { !model.outcomes.isEmpty }
        probe.userPicks([newGrant()])
        await pastTheGracePeriod()

        #expect(model.outcomes.count == 1)
        guard case .failure(.notFound("missing")) = model.outcomes.first else {
            Issue.record("Expected notFound, got \(String(describing: model.outcomes.first))")
            return
        }
        #expect(try await store.record("a") == original)
        #expect(engine.isBalanced, "\(engine.balanceReport)")
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownKeyFailsWithoutPresenting() async {
        defer { window.close() }

        model.key = "missing"
        await wait("the failure is reported") { !model.outcomes.isEmpty }

        guard case .failure(.notFound("missing")) = model.outcomes.first else {
            Issue.record("Expected notFound, got \(String(describing: model.outcomes.first))")
            return
        }
        #expect(probe.presentations == 0)
        #expect(model.key == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func changingTheKeyWhilePresentingMovesToTheNewKey() async throws {
        defer { window.close() }
        engine.addItem(at: "/Users/me/Other/B")
        try await store.add(engine.grant("/Users/me/Other/B", origin: .openPanel), key: "b")
        await present()

        model.key = "b"
        await wait("the importer is configured for the new key") {
            probe.configuration?.directoryURL?.path(percentEncoded: false) == "/Users/me/Other/"
        }
        probe.userPicks([newGrant("/Users/me/Other/New")])
        await wait("the re-grant completes") { !model.outcomes.isEmpty }

        #expect(try model.outcomes.first?.get()?.key == "b")
        #expect(try await store.record("a")?.lastKnownPath == "/Users/me/Projects/A")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRegrantThatFailsIsReportedAndClearsTheKey() async throws {
        defer { window.close() }
        await present()
        engine.addItem(at: "/Users/me/Denied")
        let grant = engine.grant("/Users/me/Denied", origin: .fileImporter)
        engine.failCreation(of: "/Users/me/Denied", with: CocoaError(.fileReadNoPermission) as NSError)

        probe.userPicks([grant])
        await wait("the failure is reported") { !model.outcomes.isEmpty }

        #expect(model.outcomes.first?.error?.bookmarkFailure == .denied)
        #expect(model.key == nil)
        #expect(engine.isBalanced, "\(engine.balanceReport)")
    }

    /// Two re-grants on one view, for two stores: each has its own importer and its own key.
    @Test(.timeLimit(.minutes(1)))
    func twoRegrantsOnOneViewWorkIndependently() async throws {
        window.close()
        let otherStore = Store(persistence: InMemoryPersistence(), service: BookmarkService(engine: engine, ledger: ScopeLedger()))
        engine.addItem(at: "/Users/me/Elsewhere/B")
        try await otherStore.add(engine.grant("/Users/me/Elsewhere/B", origin: .openPanel), key: "b")
        let otherModel = Model()
        let otherProbe = ImporterProbe()
        let both = Self.host(
            Color.clear.frame(width: 20, height: 20)
                .modifier(Regranting(model: model, store: store, probe: probe))
                .modifier(Regranting(model: otherModel, store: otherStore, probe: otherProbe))
        )
        defer { both.close() }

        otherModel.key = "b"
        await wait("the second importer presents") { otherProbe.isShowing }
        #expect(!probe.isShowing)
        #expect(otherProbe.configuration?.directoryURL?.path(percentEncoded: false) == "/Users/me/Elsewhere/")
        model.key = "a"
        await wait("the first importer presents") { probe.isShowing }

        otherProbe.userCancels()
        probe.userPicks([newGrant()])
        await wait("both complete") { !model.outcomes.isEmpty && !otherModel.outcomes.isEmpty }

        #expect(try otherModel.outcomes.first?.get() == nil)
        #expect(try model.outcomes.first?.get()?.key == "a")
        #expect(otherModel.key == nil && model.key == nil)
    }
}

private extension Result {
    var error: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
#endif
