import Bookmarks
import BookmarksUI
import SwiftUI
import UIKit

/// A small iOS app for two kinds of tests. The tests in `iOS/Tests` are hosted in it, because
/// SwiftUI's file importer needs a running app with a window scene. The UI tests in
/// `iOS/UITests` tap its buttons and then the system's document picker, which only a UI test
/// can reach, and read what the library reported from the labels below.
@main
struct IntegrationHostiOSApp: App {
    var body: some Scene {
        WindowGroup {
            PickerHarnessView()
        }
    }
}

@MainActor
@Observable
final class PickerHarness {
    let store = BookmarkStore<String, NoMetadata>(persistence: InMemoryPersistence(), service: BookmarkService(ledger: ScopeLedger()))
    let folder: URL
    var regranting: String?
    var isReady = false
    /// What the SwiftUI re-grant last reported, and how often it reported.
    var regrantOutcome = "none"
    var regrantReports = 0
    /// What `DocumentPicker.choose` last returned, and how often it returned.
    var chooseOutcome = "none"
    var chooseReturns = 0
    /// What `regrantWithDocumentPicker` last returned.
    var uikitRegrantOutcome = "none"

    init() {
        folder = URL.documentsDirectory.appending(path: "Projects/Item", directoryHint: .isDirectory)
    }

    func prepare() async {
        guard !isReady else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("note".utf8).write(to: folder.appending(path: "note.txt"))
        _ = try? await store.add(Grant(url: folder, origin: .alreadyAccessible), key: "item")
        isReady = true
    }

    func describe(_ outcome: Result<BookmarkRecord<String, NoMetadata>?, BookmarkStoreError<String>>) -> String {
        switch outcome {
        case .success(nil): "cancelled"
        case .success(let record?): "regranted \(URL(filePath: record.lastKnownPath).lastPathComponent)"
        case .failure(let error): "failed \(error)"
        }
    }

    var presenter: UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .first
    }

    func chooseWithUIKit() async {
        guard let presenter else { return }
        var configuration = PickerConfiguration.folder()
        configuration.directoryURL = folder.deletingLastPathComponent()
        let grants = await DocumentPicker.choose(configuration, from: presenter)
        store.service.relinquish(grants)
        chooseReturns += 1
        chooseOutcome = "\(grants.count) picked"
    }

    func regrantWithUIKit() async {
        guard let presenter else { return }
        do {
            uikitRegrantOutcome = describe(.success(try await store.regrantWithDocumentPicker("item", from: presenter)))
        } catch {
            uikitRegrantOutcome = describe(.failure(error))
        }
    }
}

struct PickerHarnessView: View {
    @State private var harness = PickerHarness()

    var body: some View {
        VStack(spacing: 16) {
            Text(harness.isReady ? "ready" : "preparing").accessibilityIdentifier("state")

            Button("Regrant with SwiftUI") { harness.regranting = "item" }
                .accessibilityIdentifier("regrant-swiftui")
            Text(harness.regrantOutcome).accessibilityIdentifier("regrant-outcome")
            Text("\(harness.regrantReports)").accessibilityIdentifier("regrant-reports")
            Text(harness.regranting ?? "no key").accessibilityIdentifier("regrant-key")

            Button("Choose with UIKit") { Task { await harness.chooseWithUIKit() } }
                .accessibilityIdentifier("choose-uikit")
            Text(harness.chooseOutcome).accessibilityIdentifier("choose-outcome")
            Text("\(harness.chooseReturns)").accessibilityIdentifier("choose-returns")

            Button("Regrant with UIKit") { Task { await harness.regrantWithUIKit() } }
                .accessibilityIdentifier("regrant-uikit")
            Text(harness.uikitRegrantOutcome).accessibilityIdentifier("regrant-uikit-outcome")
        }
        .padding()
        .task { await harness.prepare() }
        .bookmarkRegrant(of: $harness.regranting, in: harness.store) { outcome in
            harness.regrantReports += 1
            harness.regrantOutcome = harness.describe(outcome)
        }
    }
}
