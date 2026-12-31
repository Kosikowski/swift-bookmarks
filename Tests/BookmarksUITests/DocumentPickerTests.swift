#if canImport(UIKit) && !os(watchOS) && !os(tvOS)
@testable import BookmarksUI
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers

/// The document picker must always answer its caller: UIKit calls the delegate only when the
/// user picks or cancels, not when a presentation is ignored or the picker is dismissed from
/// code. These run on the iOS simulator; `swift test` on the Mac doesn't build them.
@MainActor
@Suite("DocumentPicker")
struct DocumentPickerTests {
    let configuration = PickerConfiguration.files([.plainText])

    /// Whether a test can put a window on screen. A Mac Catalyst test runner has no app
    /// behind it, and UIKit raises an exception when a window is made there; the iOS
    /// simulator runs these tests.
    nonisolated static var canMakeWindows: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }

    nonisolated static let needsWindow: Comment = "A Mac Catalyst test runner can't make windows; the iOS simulator runs this"

    /// A view controller in a visible window, which is what UIKit needs to present from.
    func windowedPresenter() -> (window: UIWindow, presenter: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.isHidden = false
        return (window, presenter)
    }

    /// Waits for `urls` from a picker made the way `choose` makes it, handing the picker to
    /// `act` in place of the user.
    func result(_ act: @MainActor (UIDocumentPickerViewController) -> Void) async -> [URL] {
        await withCheckedContinuation { continuation in
            let picker = DocumentPicker.makePicker(configuration, result: PickerContinuation(continuation))
            act(picker)
        }
    }

    @Test func aPresenterOutsideAWindowCannotPresent() async {
        let presenter = UIViewController()

        #expect(!DocumentPicker.canPresent(from: presenter))
        #expect(await DocumentPicker.choose(configuration, from: presenter).isEmpty)
        #expect(presenter.presentedViewController == nil)
    }

    @Test func aPresenterWhoseViewIsLoadedButNotInAWindowCannotPresent() {
        let presenter = UIViewController()
        presenter.loadViewIfNeeded()

        #expect(!DocumentPicker.canPresent(from: presenter))
    }

    @Test(.enabled(if: canMakeWindows, needsWindow))
    func aPresenterInAWindowCanPresent() {
        let (window, presenter) = windowedPresenter()
        defer { window.isHidden = true }

        #expect(DocumentPicker.canPresent(from: presenter))
    }

    /// UIKit ignores a second presentation and calls nobody back, which used to leave the
    /// caller waiting for ever.
    @Test(.enabled(if: canMakeWindows, needsWindow), .timeLimit(.minutes(1)))
    func aPresenterThatIsAlreadyPresentingReturnsNothing() async {
        let (window, presenter) = windowedPresenter()
        defer { window.isHidden = true }
        let sheet = UIViewController()
        presenter.present(sheet, animated: false)

        #expect(!DocumentPicker.canPresent(from: presenter))
        #expect(await DocumentPicker.choose(configuration, from: presenter).isEmpty)
        #expect(presenter.presentedViewController === sheet)
    }

    @Test func thePickerTakesTheConfiguration() async {
        let folder = URL(filePath: "/tmp/somewhere", directoryHint: .isDirectory)
        var configuration = PickerConfiguration.files([.plainText], multiple: true)
        configuration.directoryURL = folder

        _ = await withCheckedContinuation { continuation in
            let picker = DocumentPicker.makePicker(configuration, result: PickerContinuation(continuation))
            #expect(picker.allowsMultipleSelection)
            #expect(picker.directoryURL == folder)
            #expect(picker.delegate != nil)
            picker.delegate?.documentPickerWasCancelled?(picker)
        }
    }

    @Test func pickedDocumentsAreReturned() async {
        let picked = [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b.txt")]

        let urls = await result { picker in
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: picked)
        }

        #expect(urls == picked)
    }

    @Test func cancellingReturnsNothing() async {
        let urls = await result { picker in
            picker.delegate?.documentPickerWasCancelled?(picker)
        }

        #expect(urls.isEmpty)
    }

    /// A picker dismissed from code gets no delegate call. Once UIKit lets go of it, its
    /// delegate goes too, and that answers the caller.
    @Test(.timeLimit(.minutes(1)))
    func aPickerThatGoesAwayWithoutACallbackReturnsNothing() async {
        let urls = await result { _ in }

        #expect(urls.isEmpty)
    }

    @Test func onlyTheFirstAnswerCounts() async {
        let first = [URL(filePath: "/tmp/first.txt")]

        let urls = await result { picker in
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: first)
            picker.delegate?.documentPickerWasCancelled?(picker)
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [URL(filePath: "/tmp/late.txt")])
        }

        #expect(urls == first)
    }

    @Test func cancellingAPresentationAnswersAndIgnoresALaterPick() async {
        let presentation = DocumentPicker.Presentation()

        let urls = await withCheckedContinuation { continuation in
            let result = PickerContinuation(continuation)
            let picker = DocumentPicker.makePicker(configuration, result: result)
            presentation.result = result
            presentation.picker = picker
            presentation.cancel()
            presentation.cancel()
            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [URL(filePath: "/tmp/late.txt")])
        }

        #expect(urls.isEmpty)
    }

    @Test func aPresentationHoldsItsPickerWeakly() {
        let presentation = DocumentPicker.Presentation()

        do {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.plainText])
            presentation.picker = picker
            #expect(presentation.picker != nil)
        }

        #expect(presentation.picker == nil, "only UIKit keeps a presented picker alive")
    }

    /// A caller that is cancelled while it waits gets its answer straight away, whether the
    /// picker made it to the screen or, as in a test runner without the picker's service,
    /// UIKit never showed it.
    @Test(.enabled(if: canMakeWindows, needsWindow), .timeLimit(.minutes(1)))
    func cancellingTheCallingTaskReturnsNothing() async {
        let (window, presenter) = windowedPresenter()
        defer { window.isHidden = true }
        let configuration = configuration

        let choosing = Task { @MainActor in await DocumentPicker.choose(configuration, from: presenter) }
        for _ in 0..<50 where presenter.presentedViewController == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        choosing.cancel()

        #expect(await choosing.value.isEmpty)
    }

    @Test(.enabled(if: canMakeWindows, needsWindow), .timeLimit(.minutes(1)))
    func aTaskCancelledBeforeItStartsReturnsNothing() async {
        let (window, presenter) = windowedPresenter()
        defer { window.isHidden = true }
        let configuration = configuration

        let choosing = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await DocumentPicker.choose(configuration, from: presenter)
        }

        #expect(await choosing.value.isEmpty)
    }
}

#endif
