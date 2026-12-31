#if canImport(UIKit) && !os(watchOS) && !os(tvOS)
import os
public import UIKit
public import UniformTypeIdentifiers

/// Presents `UIDocumentPickerViewController` and returns what the user picked as grants.
///
/// The picker starts in the configuration's ``PickerConfiguration/directoryURL`` and offers
/// its content types. UIKit's picker has no message, button title, hidden-file or new-folder
/// setting, so those parts of the configuration apply to the Mac's open panel only.
@MainActor
public enum DocumentPicker {
    /// Presents a document picker from `presenter` and returns the picked items, or an empty
    /// array when cancelled.
    ///
    /// The returned grants don't have access started; adopting them starts it around bookmark
    /// creation.
    ///
    /// It also returns an empty array, without presenting, when `presenter` can't present:
    /// it isn't in a window, or it's presenting something already. UIKit ignores such a
    /// presentation and never calls back. Cancelling the calling task dismisses the picker
    /// and returns an empty array, as does dismissing the picker from code.
    public static func choose(_ configuration: PickerConfiguration, from presenter: UIViewController) async -> [Grant] {
        guard canPresent(from: presenter) else {
            Logger(subsystem: "swift-bookmarks", category: "ui")
                .error("The document picker wasn't presented: its presenter isn't in a window, or is presenting already")
            return []
        }
        let presentation = Presentation()
        let urls = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let result = PickerContinuation(continuation)
                presentation.result = result
                // Only UIKit keeps the picker from here on, so when it lets go of one that was
                // dismissed without a delegate call, the delegate's `deinit` resumes.
                let picker = makePicker(configuration, result: result)
                presentation.picker = picker
                presenter.present(picker, animated: true)
            }
        } onCancel: {
            Task { @MainActor in presentation.cancel() }
        }
        return GrantMapping.grants(from: urls, origin: .documentPicker)
    }

    /// Whether UIKit would present from `presenter`, instead of logging and doing nothing.
    static func canPresent(from presenter: UIViewController) -> Bool {
        presenter.viewIfLoaded?.window != nil && presenter.presentedViewController == nil
    }

    /// A picker for `configuration` whose delegate resumes `result`: with what the user
    /// picked, or with nothing when they cancel or the picker goes away some other way.
    static func makePicker(_ configuration: PickerConfiguration, result: PickerContinuation) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: configuration.pickerContentTypes, asCopy: false)
        picker.allowsMultipleSelection = configuration.allowsMultipleSelection
        picker.directoryURL = configuration.directoryURL
        let delegate = PickerDelegate(result: result)
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &PickerDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return picker
    }

    /// The picker on screen and the caller waiting for it, for cancelling from outside.
    @MainActor
    final class Presentation {
        weak var picker: UIDocumentPickerViewController?
        var result: PickerContinuation?

        func cancel() {
            picker?.dismiss(animated: true)
            result?.resume(returning: [])
        }
    }
}

extension BookmarkStore {
    /// Asks the user to pick the item for `key` again with the document picker, starting in
    /// the folder that held it, and replaces its bookmark: the counterpart on iOS, visionOS and
    /// Mac Catalyst of ``regrantWithOpenPanel(_:message:prompt:attachedTo:)`` on the Mac.
    ///
    /// The picker offers folders when the item was a folder, and files of `fileTypes`
    /// otherwise. It shows no message; explain why the item is needed before presenting it.
    ///
    /// - Returns: The updated record, or `nil` when the user cancelled.
    @MainActor
    public func regrantWithDocumentPicker(
        _ key: Key,
        from presenter: UIViewController,
        fileTypes: [UTType] = [.item]
    ) async throws(Failure) -> Record? {
        let configuration = try await regrantConfiguration(for: key, fileTypes: fileTypes)
        return try await regrant(key, withFirstOf: await DocumentPicker.choose(configuration, from: presenter))
    }
}

@MainActor
private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
    static var key: UInt8 = 0

    private let result: PickerContinuation

    init(result: PickerContinuation) {
        self.result = result
    }

    deinit {
        result.resume(returning: [])
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        result.resume(returning: urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        result.resume(returning: [])
    }
}
#endif
