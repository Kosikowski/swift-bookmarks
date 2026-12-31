import AppKit
import BookmarksUI
import SwiftUI
import Testing
import UniformTypeIdentifiers

/// How SwiftUI itself treats several file importers in one view, with the system's importer in
/// a window of the running app. The library's modifiers are built on these facts, and their
/// documentation states them, so a change in SwiftUI shows up here first.
///
/// Each case puts an open panel on screen for a moment and cancels it.
@MainActor
@Suite("SwiftUI: several file importers in one view", .serialized)
struct ImporterStructureTests {
    @MainActor
    @Observable
    final class Flags {
        var first = false
        var second = false
    }

    enum Structure: String, CaseIterable, Sendable {
        /// Both attached to the same view.
        case sameView
        /// Each in a background of its own.
        case twoBackgrounds
        /// A plain importer on the view, then one in a background.
        case plainThenBackground
        /// One in a background, then a plain importer on the result.
        case backgroundThenPlain
        /// The library's importer twice.
        case twoLibraryImporters
        /// A plain importer, then the library's.
        case plainThenLibrary
        /// The library's importer, then a plain one.
        case libraryThenPlain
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

    /// Whether each of the two importers presented a panel, one after the other.
    func presentations(of structure: Structure) async -> (first: Bool, second: Bool) {
        let flags = Flags()
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 150), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Content(structure: structure, flags: flags))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try? await Task.sleep(for: .milliseconds(300))

        func presents(_ show: () -> Void) async -> Bool {
            show()
            for _ in 0..<100 where window.attachedSheet == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let presented = window.attachedSheet != nil
            (window.attachedSheet as? NSSavePanel)?.cancel(nil)
            for _ in 0..<100 where window.attachedSheet != nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(300))
            return presented
        }

        let first = await presents { flags.first = true }
        let second = await presents { flags.second = true }
        return (first, second)
    }

    /// Why the library never sets an importer's binding to `false` itself: the panel goes
    /// away, and that importer doesn't present again. If this starts failing, SwiftUI changed,
    /// and `RegrantSession` could close an importer the caller gave up on instead of leaving
    /// it for the user to close.
    @Test(.timeLimit(.minutes(2)))
    func anImporterClosedFromCodeNeverPresentsAgain() async {
        let flags = Flags()
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 150), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // `sameView` with only its outer importer used: one plain importer.
        window.contentView = NSHostingView(rootView: Content(structure: .sameView, flags: flags))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try? await Task.sleep(for: .milliseconds(300))

        func waitForSheet(_ present: Bool, ticks: Int) async -> Bool {
            for _ in 0..<ticks where (window.attachedSheet != nil) != present {
                try? await Task.sleep(for: .milliseconds(20))
            }
            return (window.attachedSheet != nil) == present
        }

        flags.second = true
        #expect(await waitForSheet(true, ticks: 150), "the importer presents")
        flags.second = false
        #expect(await waitForSheet(false, ticks: 150), "setting the binding to false removes the panel")
        try? await Task.sleep(for: .seconds(1))

        flags.second = true
        let presentedAgain = await waitForSheet(true, ticks: 150)
        #expect(!presentedAgain, "SwiftUI now presents an importer again after it was closed from code")
        (window.attachedSheet as? NSSavePanel)?.cancel(nil)
        try? await Task.sleep(for: .milliseconds(300))
    }

    @Test(.timeLimit(.minutes(2)))
    func onTheSameViewOnlyTheOuterOnePresents() async {
        let result = await presentations(of: .sameView)

        #expect(!result.first)
        #expect(result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func inBackgroundsOfTheirOwnBothPresent() async {
        let result = await presentations(of: .twoBackgrounds)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedFirstLeavesABackgroundOneWorking() async {
        let result = await presentations(of: .plainThenBackground)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedAfterHidesTheOnesInside() async {
        let result = await presentations(of: .backgroundThenPlain)

        #expect(!result.first, "the plain importer hides importers inside the view it's attached to")
        #expect(result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func twoOfTheLibrarysImportersOnOneViewBothPresent() async {
        let result = await presentations(of: .twoLibraryImporters)

        #expect(result.first && result.second)
    }

    @Test(.timeLimit(.minutes(2)))
    func theLibrarysImporterWorksAfterAPlainOne() async {
        let result = await presentations(of: .plainThenLibrary)

        #expect(result.first && result.second)
    }

    /// The limit the modifiers' documentation states.
    @Test(.timeLimit(.minutes(2)))
    func aPlainImporterAppliedAfterTheLibrarysHidesIt() async {
        let result = await presentations(of: .libraryThenPlain)

        #expect(!result.first)
        #expect(result.second)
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
