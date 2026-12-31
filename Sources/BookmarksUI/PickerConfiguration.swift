@_exported public import Bookmarks
public import Foundation
public import UniformTypeIdentifiers

/// What a folder or file picker offers.
public struct PickerConfiguration: Sendable, Hashable {
    /// Text shown in the picker, such as why access is needed.
    public var message: String?
    /// The title of the confirm button.
    public var prompt: String?
    /// Where the picker starts.
    public var directoryURL: URL?
    /// Whether folders can be picked.
    public var allowsFolders: Bool
    /// The file types that can be picked. Empty means no files.
    public var allowedContentTypes: [UTType]
    /// Whether several items can be picked at once.
    public var allowsMultipleSelection: Bool
    /// Whether the user can create folders in the picker (macOS).
    public var canCreateFolders: Bool
    /// Whether hidden files are shown (macOS).
    public var showsHiddenFiles: Bool

    /// Creates a configuration.
    public init(
        message: String? = nil,
        prompt: String? = nil,
        directoryURL: URL? = nil,
        allowsFolders: Bool = true,
        allowedContentTypes: [UTType] = [],
        allowsMultipleSelection: Bool = false,
        canCreateFolders: Bool = false,
        showsHiddenFiles: Bool = false
    ) {
        self.message = message
        self.prompt = prompt
        self.directoryURL = directoryURL
        self.allowsFolders = allowsFolders
        self.allowedContentTypes = allowedContentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.canCreateFolders = canCreateFolders
        self.showsHiddenFiles = showsHiddenFiles
    }

    /// Picks one folder.
    public static func folder(message: String? = nil, directoryURL: URL? = nil) -> PickerConfiguration {
        PickerConfiguration(message: message, directoryURL: directoryURL)
    }

    /// Picks files of the given types.
    public static func files(_ types: [UTType], multiple: Bool = false, message: String? = nil) -> PickerConfiguration {
        PickerConfiguration(message: message, allowsFolders: false, allowedContentTypes: types, allowsMultipleSelection: multiple)
    }

    /// The content types a system picker should offer.
    public var pickerContentTypes: [UTType] {
        allowsFolders ? [.folder] + allowedContentTypes : allowedContentTypes
    }

    /// Whether files can be picked.
    public var allowsFiles: Bool {
        !allowedContentTypes.isEmpty
    }
}

/// Builds a picker configuration for re-granting access to a stored item.
public enum RegrantConfiguration {
    /// A configuration that starts in the folder that held the item.
    ///
    /// The picker offers folders when the bookmark recorded a folder, and files of
    /// `fileTypes` otherwise. Without recorded values, a path without an extension counts as
    /// a folder.
    ///
    /// A package, such as an `.rtfd` document or an app, is a directory on disk that pickers
    /// treat as a file, so a folder-only picker couldn't select it. A recorded directory whose
    /// extension names a package type is offered as a file of that type. One whose extension
    /// the system doesn't know may be a package of an app that isn't installed, or a folder
    /// with a dot in its name, so both folders and files are offered.
    public static func make<Key, Metadata>(
        for record: BookmarkRecord<Key, Metadata>,
        recorded: RecordedValues?,
        message: String? = nil,
        prompt: String? = nil,
        fileTypes: [UTType] = [.item]
    ) -> PickerConfiguration {
        let lastKnown = URL(filePath: record.lastKnownPath)
        let isDirectory = recorded?.isDirectory ?? lastKnown.pathExtension.isEmpty
        let offer = Offer(isDirectory: isDirectory, pathExtension: lastKnown.pathExtension, fileTypes: fileTypes)
        return PickerConfiguration(
            message: message,
            prompt: prompt,
            directoryURL: lastKnown.deletingLastPathComponent(),
            allowsFolders: offer.allowsFolders,
            allowedContentTypes: offer.contentTypes
        )
    }

    /// Whether to offer folders, files or both for an item to pick again.
    struct Offer: Equatable {
        var allowsFolders: Bool
        var contentTypes: [UTType]

        /// - Parameter type: Looks up the type an extension names. The system's by default.
        init(
            isDirectory: Bool,
            pathExtension: String,
            fileTypes: [UTType],
            type: (String) -> UTType? = Offer.systemType
        ) {
            guard isDirectory else {
                self.init(allowsFolders: false, contentTypes: fileTypes)
                return
            }
            guard !pathExtension.isEmpty else {
                self.init(allowsFolders: true, contentTypes: [])
                return
            }
            let own = type(pathExtension)
            let withOwn = fileTypes + [own].compactMap { $0 }.filter { !fileTypes.contains($0) }
            // A type the system made up for an extension nothing declares says nothing about
            // whether the item is a package.
            if let own, own.isDeclared {
                self.init(allowsFolders: !own.conforms(to: .package), contentTypes: own.conforms(to: .package) ? withOwn : [])
            } else {
                self.init(allowsFolders: true, contentTypes: withOwn)
            }
        }

        /// The type the system knows for an extension. Package types are asked for first:
        /// the plain lookup only finds types that are files on disk, and makes one up for
        /// an extension such as `rtfd`.
        static func systemType(for pathExtension: String) -> UTType? {
            if let package = UTType(filenameExtension: pathExtension, conformingTo: .package), package.isDeclared {
                return package
            }
            return UTType(filenameExtension: pathExtension)
        }

        init(allowsFolders: Bool, contentTypes: [UTType]) {
            self.allowsFolders = allowsFolders
            self.contentTypes = contentTypes
        }
    }
}

/// Turns picker results into grants.
public enum GrantMapping {
    /// Grants for URLs a system picker returned.
    public static func grants(from urls: [URL], origin: Grant.Origin) -> [Grant] {
        urls.filter(\.isFileURL).map { Grant(url: $0, origin: origin) }
    }

    /// Grants for a SwiftUI `fileImporter` result.
    public static func grants(from result: Result<[URL], any Error>) -> Result<[Grant], any Error> {
        result.map { grants(from: $0, origin: .fileImporter) }
    }
}
