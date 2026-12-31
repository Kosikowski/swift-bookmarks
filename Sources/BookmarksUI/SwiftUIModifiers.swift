#if canImport(SwiftUI)
import Observation
public import SwiftUI
public import UniformTypeIdentifiers

extension View {
    /// Presents a file importer and hands the picked items over as grants.
    ///
    /// SwiftUI doesn't start access for importer URLs on any platform; adopting the grants
    /// starts it around bookmark creation.
    ///
    /// The importer offers the configuration's content types and starts in its
    /// ``PickerConfiguration/directoryURL`` on every platform. On macOS it also shows its
    /// ``PickerConfiguration/message``, uses its ``PickerConfiguration/prompt`` as the
    /// confirmation button's title and shows hidden files when
    /// ``PickerConfiguration/showsHiddenFiles`` is set. The document browser on iOS, iPadOS,
    /// visionOS and Mac Catalyst has no message, button title or hidden files to set, and
    /// SwiftUI's importer can't create folders anywhere; ``OpenPanelPicker`` can.
    ///
    /// SwiftUI presents one file importer per view: of two attached to the same view, only the
    /// outer one presents. This importer is attached to an invisible view of its own behind the
    /// view it modifies, so several of them, and the importers that
    /// ``bookmarkRegrant(of:in:message:prompt:fileTypes:onCompletion:)`` attaches, all present
    /// from the same view.
    ///
    /// A plain SwiftUI `fileImporter` still hides every importer inside the view it's attached
    /// to. Apply your own `fileImporter` before these modifiers, not after them, or attach it
    /// to another view:
    ///
    /// ```swift
    /// content
    ///     .fileImporter(isPresented: $importing, …) { … }     // first
    ///     .bookmarkRegrant(of: $regranting, in: store)        // then the library's
    /// ```
    ///
    /// - Parameter onCancel: Called when the user dismisses the importer without picking.
    public func bookmarkImporter(
        isPresented: Binding<Bool>,
        configuration: PickerConfiguration,
        onGrants: @escaping ([Grant]) -> Void,
        onFailure: @escaping (any Error) -> Void = { _ in },
        onCancel: @escaping () -> Void = {}
    ) -> some View {
        let dialog = FileDialogOptions(configuration)
        let handlers = ImporterHandlers(onGrants: onGrants, onFailure: onFailure)
        return background {
            ImporterAnchor()
                .fileImporter(
                    isPresented: isPresented,
                    allowedContentTypes: configuration.pickerContentTypes,
                    allowsMultipleSelection: configuration.allowsMultipleSelection,
                    onCompletion: handlers.complete,
                    onCancellation: onCancel
                )
                .fileDialogDefaultDirectory(dialog.defaultDirectory)
                .fileDialogMessage(dialog.message.map { Text(verbatim: $0) })
                .fileDialogConfirmationLabel(dialog.confirmationLabel.map { Text(verbatim: $0) })
                .fileDialogBrowserOptions(dialog.browserOptions)
        }
    }

    /// Asks the user to pick the item stored under a key again with a file importer, and
    /// replaces its bookmark: the SwiftUI counterpart of
    /// ``BookmarkStore/regrantWithOpenPanel(_:message:prompt:attachedTo:)`` and
    /// ``BookmarkStore/regrantWithDocumentPicker(_:from:fileTypes:)``, on every platform.
    ///
    /// Setting `key` presents the importer, configured by
    /// ``BookmarkStore/regrantConfiguration(for:message:prompt:fileTypes:)`` to start in the
    /// folder that held the item. `key` becomes `nil` again when the re-grant ends, and
    /// `onCompletion` gets the updated record, `nil` when the user cancelled, or the error.
    /// Setting `key` back to `nil` yourself gives the re-grant up without a completion. The
    /// importer stays until the user closes it, because SwiftUI can't close it from code
    /// without breaking it, and whatever it reports then is ignored.
    ///
    /// Several of these can be attached to the same view. A plain `fileImporter` applied after
    /// them hides them: see
    /// ``bookmarkImporter(isPresented:configuration:onGrants:onFailure:onCancel:)``.
    ///
    /// ```swift
    /// .bookmarkRegrant(of: $regranting, in: store, message: "Find “\(name)”") { result in
    ///     if case .failure(let error) = result { show(error) }
    /// }
    /// ```
    ///
    /// `message` and `prompt` show on macOS only; see
    /// ``bookmarkImporter(isPresented:configuration:onGrants:onFailure:onCancel:)``.
    public func bookmarkRegrant<Key, Metadata>(
        of key: Binding<Key?>,
        in store: BookmarkStore<Key, Metadata>,
        message: String? = nil,
        prompt: String? = nil,
        fileTypes: [UTType] = [.item],
        onCompletion: @escaping (Result<BookmarkRecord<Key, Metadata>?, BookmarkStoreError<Key>>) -> Void = { _ in }
    ) -> some View {
        modifier(RegrantImporter(
            key: key,
            store: store,
            request: RegrantRequestOptions(message: message, prompt: prompt, fileTypes: fileTypes),
            onCompletion: onCompletion,
            importer: SystemImporter.init
        ))
    }

    /// Accepts dropped files and folders and hands them over as grants.
    ///
    /// Adopt every grant you keep and pass the rest to `BookmarkService.relinquish(_:)`.
    /// `isTargeted` reports when a drag enters and leaves the view, for highlighting it.
    public func bookmarkDropDestination(
        onDrop: @escaping ([Grant]) -> Bool,
        isTargeted: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            onDrop(GrantMapping.grants(from: urls, origin: .swiftUIDrop))
        } isTargeted: { targeted in
            isTargeted(targeted)
        }
    }
}

/// Hands an importer's result over as grants or an error.
struct ImporterHandlers {
    let onGrants: ([Grant]) -> Void
    let onFailure: (any Error) -> Void

    func complete(_ result: Result<[URL], any Error>) {
        switch GrantMapping.grants(from: result) {
        case .success(let grants):
            onGrants(grants)
        case .failure(let error):
            onFailure(error)
        }
    }
}

/// How a SwiftUI file dialog presents a picker configuration.
struct FileDialogOptions: Equatable {
    var defaultDirectory: URL?
    var message: String?
    var confirmationLabel: String?
    var showsHiddenFiles: Bool

    init(_ configuration: PickerConfiguration) {
        defaultDirectory = configuration.directoryURL
        message = configuration.message
        confirmationLabel = configuration.prompt
        showsHiddenFiles = configuration.showsHiddenFiles
    }

    var browserOptions: FileDialogBrowserOptions {
        showsHiddenFiles ? [.includeHiddenFiles] : []
    }
}

struct RegrantRequestOptions: Equatable {
    var message: String?
    var prompt: String?
    var fileTypes: [UTType]
}

/// One re-grant through a SwiftUI importer: preparing the configuration, then finishing with
/// what the user picked, cancelled or what failed. The importer's callbacks only hand over.
@MainActor
@Observable
final class RegrantSession<Key: Hashable & Sendable, Metadata: Sendable & Equatable> {
    typealias Outcome = Result<BookmarkRecord<Key, Metadata>?, BookmarkStoreError<Key>>

    /// The key being re-granted and the importer's configuration, while it's presented.
    private(set) var presented: (key: Key, configuration: PickerConfiguration)?

    /// Whether a presented importer hasn't reported yet: no pick, cancellation or failure.
    private(set) var awaitsOutcome = false

    /// Whether the caller gave up on the importer that is up, by clearing the key or asking
    /// for a key that has no record. The importer stays until the user closes it, and what it
    /// reports then is dropped.
    ///
    /// It isn't closed from here: on macOS, a SwiftUI file importer whose binding is set to
    /// `false` while its panel is up loses the panel and never presents again. The
    /// integration host's `ImporterStructureTests` pin that.
    private(set) var isWithdrawn = false

    var isPresenting: Bool {
        get { presented != nil }
        set { if !newValue { presented = nil } }
    }

    /// Prepares the importer when `key` is set, or fails when there's no record for it. When
    /// `key` is cleared while the importer is up, the importer is withdrawn: it stays up, and
    /// what it reports is dropped.
    func begin(_ key: Key?, in store: BookmarkStore<Key, Metadata>, options: RegrantRequestOptions) async -> Outcome? {
        guard let key else {
            withdraw()
            return nil
        }
        return await prepare(key, in: store, options: options)
    }

    /// Gives up on the importer that is up, if one is.
    private func withdraw() {
        awaitsOutcome = false
        isWithdrawn = presented != nil
    }

    /// Whether the report now arriving is from an importer the caller gave up on. Asking uses
    /// the withdrawal up.
    private func takeWithdrawal() -> Bool {
        defer { isWithdrawn = false }
        return isWithdrawn
    }

    /// Notes that the importer reported, before the work its report starts finishes.
    func didReport() {
        awaitsOutcome = false
    }

    /// The outcome of an importer that went away without reporting anything, which leaves
    /// its key set with nothing to clear it: a cancellation. `nil` while the importer is
    /// still up or once it has reported.
    func outcomeIfAbandoned() -> Outcome? {
        guard awaitsOutcome, presented == nil else { return nil }
        awaitsOutcome = false
        return .success(nil)
    }

    /// Prepares the importer for `key`, or fails when there's no record for it.
    func prepare(_ key: Key, in store: BookmarkStore<Key, Metadata>, options: RegrantRequestOptions) async -> Outcome? {
        do {
            let configuration = try await store.regrantConfiguration(for: key, message: options.message, prompt: options.prompt, fileTypes: options.fileTypes)
            presented = (key, configuration)
            awaitsOutcome = true
            isWithdrawn = false
            return nil
        } catch {
            // An importer still up for an earlier key is no longer wanted.
            withdraw()
            return .failure(error)
        }
    }

    /// Re-grants `key` with what the user picked.
    func finish(_ key: Key, with grants: [Grant], in store: BookmarkStore<Key, Metadata>) async -> Outcome {
        presented = nil
        awaitsOutcome = false
        do {
            return .success(try await store.regrant(key, withFirstOf: grants))
        } catch {
            return .failure(error)
        }
    }

    /// Re-grants the presented key, or `fallback` when the importer already dismissed, with
    /// what the user picked. Without either, the grants are relinquished and there's nothing
    /// to report.
    func picked(_ grants: [Grant], fallback: Key?, in store: BookmarkStore<Key, Metadata>) async -> Outcome? {
        awaitsOutcome = false
        guard !takeWithdrawal(), let key = presented?.key ?? fallback else {
            presented = nil
            store.service.relinquish(grants)
            return nil
        }
        return await finish(key, with: grants, in: store)
    }

    /// Ends the re-grant because the user cancelled, or because the importer failed. There's
    /// nothing to report for an importer the caller had given up on.
    func end(failing error: (any Error)? = nil) -> Outcome? {
        presented = nil
        awaitsOutcome = false
        guard !takeWithdrawal() else { return nil }
        guard let error else { return .success(nil) }
        let nsError = error as NSError
        return .failure(.bookmark(BookmarkError(.other(domain: nsError.domain, code: nsError.code), underlying: error)))
    }
}

/// An invisible view for a file importer to attach to. SwiftUI presents one importer per
/// view, so each importer the library attaches gets a view of its own, in a background.
/// The integration host's `ImporterTests` check with the system's importer that this works.
struct ImporterAnchor: View {
    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What an importer reports: what was picked, a failure, or that the user cancelled.
struct ImporterCallbacks {
    let onGrants: ([Grant]) -> Void
    let onFailure: (any Error) -> Void
    let onCancel: () -> Void
}

/// The system's file importer, as ``RegrantImporter`` presents it.
struct SystemImporter: ViewModifier {
    @Binding var isPresented: Bool
    let configuration: PickerConfiguration
    let callbacks: ImporterCallbacks

    init(isPresented: Binding<Bool>, configuration: PickerConfiguration, callbacks: ImporterCallbacks) {
        _isPresented = isPresented
        self.configuration = configuration
        self.callbacks = callbacks
    }

    func body(content: Content) -> some View {
        content.bookmarkImporter(
            isPresented: $isPresented,
            configuration: configuration,
            onGrants: callbacks.onGrants,
            onFailure: callbacks.onFailure,
            onCancel: callbacks.onCancel
        )
    }
}

/// Presents an importer for the key it's given and re-grants the key with what comes back.
///
/// The importer is a parameter so tests can stand in for the system's, which needs a person.
struct RegrantImporter<Key: Hashable & Sendable, Metadata: Sendable & Equatable, Importer: ViewModifier>: ViewModifier {
    @Binding var key: Key?
    let store: BookmarkStore<Key, Metadata>
    let request: RegrantRequestOptions
    /// How long after the importer went away a pick or cancellation may still arrive.
    var reportGracePeriod: Duration = .milliseconds(500)
    let onCompletion: (RegrantSession<Key, Metadata>.Outcome) -> Void
    let importer: (Binding<Bool>, PickerConfiguration, ImporterCallbacks) -> Importer
    @State private var session = RegrantSession<Key, Metadata>()

    func body(content: Content) -> some View {
        content
            .task(id: key) {
                complete(await session.begin(key, in: store, options: request))
            }
            .modifier(importer(
                $session.isPresenting,
                session.presented?.configuration ?? PickerConfiguration(),
                ImporterCallbacks(
                    onGrants: { grants in
                        session.didReport()
                        Task { complete(await session.picked(grants, fallback: key, in: store)) }
                    },
                    onFailure: { complete(session.end(failing: $0)) },
                    onCancel: { complete(session.end()) }
                )
            ))
            .onChange(of: session.isPresenting) { _, isPresenting in
                guard !isPresenting else { return }
                // SwiftUI reports a pick or a cancellation around the time it dismisses. An
                // importer that goes away without either, such as when its view is removed,
                // would leave the key set, and setting the same key again would do nothing.
                Task {
                    try? await Task.sleep(for: reportGracePeriod)
                    complete(session.outcomeIfAbandoned())
                }
            }
    }

    private func complete(_ outcome: RegrantSession<Key, Metadata>.Outcome?) {
        guard let outcome else { return }
        key = nil
        onCompletion(outcome)
    }
}
#endif
