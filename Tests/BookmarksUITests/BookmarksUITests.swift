import Bookmarks
import BookmarksTesting
@testable import BookmarksUI
import Foundation
import Testing
import UniformTypeIdentifiers

@Suite("PickerConfiguration")
struct PickerConfigurationTests {
    @Test func defaultsPickOneFolder() {
        let configuration = PickerConfiguration()

        #expect(configuration.allowsFolders)
        #expect(!configuration.allowsFiles)
        #expect(!configuration.allowsMultipleSelection)
        #expect(configuration.pickerContentTypes == [.folder])
        #expect(configuration == .folder())
    }

    @Test func folderPresetKeepsMessageAndLocation() {
        let start = URL(filePath: "/Users/me")

        let configuration = PickerConfiguration.folder(message: "Choose your projects folder", directoryURL: start)

        #expect(configuration.message == "Choose your projects folder")
        #expect(configuration.directoryURL == start)
    }

    @Test func filesPresetOffersOnlyTheTypes() {
        let configuration = PickerConfiguration.files([.plainText, .pdf], multiple: true)

        #expect(!configuration.allowsFolders)
        #expect(configuration.allowsFiles)
        #expect(configuration.allowsMultipleSelection)
        #expect(configuration.pickerContentTypes == [.plainText, .pdf])
    }

    @Test func foldersAndFilesTogether() {
        let configuration = PickerConfiguration(allowedContentTypes: [.image])

        #expect(configuration.pickerContentTypes == [.folder, .image])
    }
}

@Suite("RegrantConfiguration")
struct RegrantConfigurationTests {
    func record(_ path: String) -> BookmarkRecord<String, NoMetadata> {
        BookmarkRecord(key: "k", data: BookmarkData(Data()), kind: .appScoped(.readWrite), lastKnownPath: path, createdAt: Date(), metadata: NoMetadata())
    }

    @Test func startsNextToTheLastKnownLocation() {
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Projects/App"), recorded: RecordedValues(isDirectory: true), message: "Find App", prompt: "Grant")

        #expect(configuration.directoryURL?.path(percentEncoded: false) == "/Users/me/Projects/")
        #expect(configuration.message == "Find App")
        #expect(configuration.prompt == "Grant")
        #expect(configuration.allowsFolders)
        #expect(!configuration.allowsFiles)
    }

    @Test func offersFilesWhenTheBookmarkRecordedAFile() {
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Notes"), recorded: RecordedValues(isDirectory: false), fileTypes: [.plainText])

        #expect(!configuration.allowsFolders)
        #expect(configuration.allowedContentTypes == [.plainText])
    }

    @Test(arguments: [("/Users/me/Folder", true), ("/Users/me/Notes.md", false)])
    func guessesFromTheExtensionWithoutRecordedValues(_ path: String, _ isFolder: Bool) {
        let configuration = RegrantConfiguration.make(for: record(path), recorded: nil)

        #expect(configuration.allowsFolders == isFolder)
        #expect(configuration.allowsFiles == !isFolder)
    }
}

/// A package is a directory on disk that pickers treat as a file, so a picker that offers
/// folders only can't select it.
@Suite("RegrantConfiguration: packages")
struct RegrantPackageTests {
    typealias Offer = RegrantConfiguration.Offer

    func record(_ path: String) -> BookmarkRecord<String, NoMetadata> {
        BookmarkRecord(key: "k", data: BookmarkData(Data()), kind: .appScoped(.readWrite), lastKnownPath: path, createdAt: Date(), metadata: NoMetadata())
    }

    @Test(arguments: ["/Users/me/Notes.rtfd", "/Applications/Thing.app"])
    func aRecordedPackageIsOfferedAsAFile(_ path: String) throws {
        let configuration = RegrantConfiguration.make(for: record(path), recorded: RecordedValues(isDirectory: true))
        let own = try #require(RegrantConfiguration.Offer.systemType(for: URL(filePath: path).pathExtension))

        #expect(own.conforms(to: .package))
        #expect(!configuration.allowsFolders)
        #expect(configuration.allowsFiles)
        #expect(configuration.allowedContentTypes == [.item, own])
        #expect(configuration.pickerContentTypes.contains(own))
        #expect(!configuration.pickerContentTypes.contains(.folder))
    }

    @Test func aPackagesOwnTypeJoinsNarrowerFileTypes() {
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Notes.rtfd"), recorded: RecordedValues(isDirectory: true), fileTypes: [.plainText])

        #expect(configuration.allowedContentTypes == [.plainText, .rtfd])
    }

    @Test func aPackagesOwnTypeIsNotListedTwice() {
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Notes.rtfd"), recorded: RecordedValues(isDirectory: true), fileTypes: [.rtfd])

        #expect(configuration.allowedContentTypes == [.rtfd])
    }

    @Test func aFolderWithoutAnExtensionIsStillAFolder() {
        let offer = Offer(isDirectory: true, pathExtension: "", fileTypes: [.item])

        #expect(offer == Offer(allowsFolders: true, contentTypes: []))
    }

    @Test func aFolderWhoseExtensionNamesAFileTypeIsStillAFolder() {
        // A folder called "Archive.txt" is a folder: plain text isn't a package type.
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Archive.txt"), recorded: RecordedValues(isDirectory: true))

        #expect(configuration.allowsFolders)
        #expect(!configuration.allowsFiles)
    }

    @Test func anExtensionNothingDeclaresOffersFoldersAndFiles() throws {
        let path = "/Users/me/Project.swiftbookmarksunknownext"
        let configuration = RegrantConfiguration.make(for: record(path), recorded: RecordedValues(isDirectory: true), fileTypes: [.json])
        let made = try #require(UTType(filenameExtension: "swiftbookmarksunknownext"))

        #expect(!made.isDeclared)
        #expect(configuration.allowsFolders)
        #expect(configuration.allowedContentTypes == [.json, made])
    }

    @Test func anExtensionWithoutAnyTypeOffersFoldersAndTheGivenFiles() {
        let offer = Offer(isDirectory: true, pathExtension: "x", fileTypes: [.json]) { _ in nil }

        #expect(offer == Offer(allowsFolders: true, contentTypes: [.json]))
    }

    @Test func thePlainLookupAloneWouldMissPackageTypes() throws {
        // Why `systemType` asks for a package first.
        let plain = try #require(UTType(filenameExtension: "rtfd"))

        #expect(!plain.conforms(to: .package))
        #expect(RegrantConfiguration.Offer.systemType(for: "rtfd") == .rtfd)
        #expect(RegrantConfiguration.Offer.systemType(for: "txt") == .plainText)
    }

    @Test func aFileIsNeverOfferedAsAFolderWhateverItsExtension() {
        let offer = Offer(isDirectory: false, pathExtension: "rtfd", fileTypes: [.item])

        #expect(offer == Offer(allowsFolders: false, contentTypes: [.item]))
    }

    @Test func withoutRecordedValuesAPackagePathCountsAsAFile() {
        let configuration = RegrantConfiguration.make(for: record("/Users/me/Notes.rtfd"), recorded: nil)

        #expect(!configuration.allowsFolders)
        #expect(configuration.allowsFiles)
    }
}

@Suite("GrantMapping")
struct GrantMappingTests {
    struct Failure: Error {}

    @Test func keepsFileURLsWithTheirOrigin() {
        let urls = [URL(filePath: "/a"), URL(string: "https://example.com")!, URL(filePath: "/b")]

        let grants = GrantMapping.grants(from: urls, origin: .appKitDrop)

        #expect(grants.map(\.url) == [URL(filePath: "/a"), URL(filePath: "/b")])
        #expect(grants.map(\.origin) == [.appKitDrop, .appKitDrop])
    }

    @Test func importerResultsBecomeImporterGrants() throws {
        let grants = try GrantMapping.grants(from: .success([URL(filePath: "/a")])).get()

        #expect(grants.map(\.url) == [URL(filePath: "/a")])
        #expect(grants.map(\.origin) == [.fileImporter])
    }

    @Test func importerFailuresPassThrough() {
        #expect(throws: Failure.self) { try GrantMapping.grants(from: .failure(Failure())).get() }
    }
}

@Suite("PickerContinuation")
struct PickerContinuationTests {
    @Test func resumesOnceWithTheFirstResult() async {
        let picked = URL(filePath: "/picked")

        let urls = await withCheckedContinuation { continuation in
            let result = PickerContinuation(continuation)
            result.resume(returning: [picked])
            result.resume(returning: [])
        }

        #expect(urls == [picked])
    }
}

#if os(macOS)
import AppKit

@Suite("OpenPanelPicker")
@MainActor
struct OpenPanelPickerTests {
    @Test func configuresThePanel() {
        let panel = NSOpenPanel()
        let configuration = PickerConfiguration(
            message: "Pick",
            prompt: "Allow",
            directoryURL: URL(filePath: "/tmp"),
            allowsFolders: false,
            allowedContentTypes: [.plainText],
            allowsMultipleSelection: true,
            canCreateFolders: true,
            showsHiddenFiles: true
        )

        OpenPanelPicker.configure(panel, with: configuration)

        #expect(panel.message == "Pick")
        #expect(panel.prompt == "Allow")
        #expect(!panel.canChooseDirectories)
        #expect(panel.canChooseFiles)
        #expect(panel.allowedContentTypes == [.plainText])
        #expect(panel.allowsMultipleSelection)
        #expect(panel.canCreateDirectories)
        #expect(panel.showsHiddenFiles)
        #expect(panel.resolvesAliases)
    }

    @Test func aPanelForAPackageLetsItBeChosen() {
        let record = BookmarkRecord<String, NoMetadata>(key: "k", data: BookmarkData(Data()), kind: .appScoped(.readWrite), lastKnownPath: "/Users/me/Notes.rtfd", createdAt: Date(), metadata: NoMetadata())
        let panel = NSOpenPanel()

        OpenPanelPicker.configure(panel, with: RegrantConfiguration.make(for: record, recorded: RecordedValues(isDirectory: true)))

        #expect(panel.canChooseFiles)
        #expect(!panel.canChooseDirectories)
        #expect(panel.allowedContentTypes.contains(.rtfd))
    }

    @Test func regrantingAnUnknownKeyFailsWithoutAPanel() async {
        let store = BookmarkStore<String, NoMetadata>(
            persistence: InMemoryPersistence(),
            service: BookmarkService(engine: FakeBookmarkEngine())
        )

        await #expect(throws: BookmarkStoreError<String>.self) {
            try await store.regrantWithOpenPanel("missing")
        }
    }
}
#endif
