@testable import Bookmarks
import BookmarksTesting
import Foundation
import Testing

@Suite("FailureClassifier")
struct FailureClassifierTests {
    let mountedPaths: Set<String> = ["/", "/Volumes/Mounted"]

    var classifier: FailureClassifier {
        let mounted = mountedPaths
        return FailureClassifier { mounted.contains($0) }
    }

    func cocoa(_ code: CocoaError.Code) -> NSError {
        CocoaError.error(code) as NSError
    }

    func posix(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    @Test(arguments: [CocoaError.Code.fileNoSuchFile, .fileReadNoSuchFile])
    func missingWithoutRecordedValues(_ code: CocoaError.Code) {
        #expect(classifier.classify(cocoa(code), recorded: nil) == .missing)
    }

    @Test func missingOnTheBootVolume() {
        let recorded = RecordedValues(path: "/Users/me/Gone", volumePath: "/")

        #expect(classifier.classify(cocoa(.fileNoSuchFile), recorded: recorded) == .missing)
    }

    @Test func missingOnAMountedVolume() {
        let recorded = RecordedValues(path: "/Volumes/Mounted/Gone", volumePath: "/Volumes/Mounted", volumeName: "Mounted")

        #expect(classifier.classify(cocoa(.fileNoSuchFile), recorded: recorded) == .missing)
    }

    @Test(arguments: [CocoaError.Code.fileNoSuchFile, .fileReadNoSuchFile])
    func unmountedVolume(_ code: CocoaError.Code) {
        let recorded = RecordedValues(path: "/Volumes/Backup/Folder", volumePath: "/Volumes/Backup", volumeName: "Backup")

        #expect(classifier.classify(cocoa(code), recorded: recorded) == .volumeUnavailable(name: "Backup"))
    }

    @Test func posixNoEntryFollowsTheSameVolumeRules() {
        let recorded = RecordedValues(volumePath: "/Volumes/Backup", volumeName: "Backup")

        #expect(classifier.classify(posix(ENOENT), recorded: recorded) == .volumeUnavailable(name: "Backup"))
        #expect(classifier.classify(posix(ENOENT), recorded: nil) == .missing)
    }

    @Test func corruptWhenTheBytesRecordNothing() {
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: nil) == .corrupt)
    }

    /// Inside the App Sandbox, a scoped bookmark to a deleted item fails with 259 as well.
    @Test func aRejectedBookmarkWithNothingAtItsPathIsMissing() {
        let classifier = FailureClassifier(isVolumeMounted: { $0 == "/" }, itemExists: { $0 == "/Users/me/Here" ? true : $0 == "/Users/me/Gone" ? false : nil })

        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: RecordedValues(path: "/Users/me/Gone")) == .missing)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: RecordedValues(path: "/Users/me/Here")) == .needsRegrant)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: RecordedValues(path: "/Users/me/Unknown")) == .needsRegrant)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: RecordedValues(name: "NoPath")) == .needsRegrant)
        let onVolume = RecordedValues(path: "/Volumes/Backup/Gone", volumePath: "/Volumes/Backup", volumeName: "Backup")
        #expect(FailureClassifier(isVolumeMounted: { _ in false }, itemExists: { _ in false }).classify(cocoa(.fileReadCorruptFile), recorded: onVolume) == .volumeUnavailable(name: "Backup"))
    }

    @Test func aRejectedBookmarkToAnItemThatMovedNeedsARegrant() {
        let moved = FileIdentity(volumeUUID: "V", fileID: 1)
        let deleted = FileIdentity(volumeUUID: "V", fileID: 2)
        let unknown = FileIdentity(volumeUUID: "V", fileID: 3)
        let classifier = FailureClassifier(
            isVolumeMounted: { $0 == "/" },
            itemExists: { _ in false },
            identityExists: { $0 == moved ? true : $0 == deleted ? false : nil }
        )
        let recorded = RecordedValues(path: "/Users/me/Old")

        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: recorded, identity: moved) == .needsRegrant)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: recorded, identity: deleted) == .missing)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: recorded, identity: unknown) == .missing)
        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: recorded) == .missing)
        #expect(classifier.classify(cocoa(.fileNoSuchFile), recorded: recorded, identity: moved) == .missing, "only a rejected bookmark is in doubt")
    }

    @Test func regrantWhenReadableBytesAreRejected() {
        let recorded = RecordedValues(path: "/Users/me/Folder")

        #expect(classifier.classify(cocoa(.fileReadCorruptFile), recorded: recorded) == .needsRegrant)
    }

    @Test(arguments: [CocoaError.Code.fileReadUnknown, .fileReadNoPermission, .fileWriteNoPermission])
    func deniedCocoaErrors(_ code: CocoaError.Code) {
        #expect(classifier.classify(cocoa(code), recorded: nil) == .denied)
    }

    @Test(arguments: [EPERM, EACCES])
    func deniedPOSIXErrors(_ code: Int32) {
        #expect(classifier.classify(posix(code), recorded: nil) == .denied)
    }

    @Test func timeouts() {
        #expect(classifier.classify(posix(ETIMEDOUT), recorded: nil) == .timedOut)
    }

    @Test func unknownErrors() {
        let error = NSError(domain: "Custom", code: 17)

        #expect(classifier.classify(error, recorded: nil) == .other(domain: "Custom", code: 17))
    }

    @Test func classifiesTheUnderlyingErrorOfAnUnknownWrapper() {
        let error = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: posix(EPERM)])

        #expect(classifier.classify(error, recorded: nil) == .denied)
    }

    @Test func keepsTheOuterErrorWhenTheUnderlyingOneIsUnknownToo() {
        let inner = NSError(domain: "Inner", code: 2)
        let error = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: inner])

        #expect(classifier.classify(error, recorded: nil) == .other(domain: "Wrapper", code: 1))
    }

    /// Two disks called "Untitled", one unplugged and the other mounted in its place: the
    /// item isn't gone, and a policy that drops missing items must not drop it.
    @Suite("Another volume where the item's volume was")
    struct ReplacedVolume {
        let recorded = RecordedValues(path: "/Volumes/Untitled/Item", volumePath: "/Volumes/Untitled", volumeName: "Untitled")
        let identity = FileIdentity(volumeUUID: "ORIGINAL", fileID: 7)

        func classifier(mounted uuid: String?) -> FailureClassifier {
            FailureClassifier(isVolumeMounted: { $0 == "/Volumes/Untitled" }, volumeUUID: { _ in uuid })
        }

        @Test(arguments: [CocoaError.Code.fileNoSuchFile, .fileReadNoSuchFile])
        func isAVolumeThatIsUnavailable(_ code: CocoaError.Code) {
            let failure = classifier(mounted: "OTHER").classify(CocoaError.error(code), recorded: recorded, identity: identity)

            #expect(failure == .volumeUnavailable(name: "Untitled"))
        }

        @Test func alsoForPOSIXAndSandboxErrors() {
            let classifier = FailureClassifier(
                isVolumeMounted: { $0 == "/Volumes/Untitled" },
                itemExists: { _ in false },
                volumeUUID: { _ in "OTHER" }
            )

            #expect(classifier.classify(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)), recorded: recorded, identity: identity) == .volumeUnavailable(name: "Untitled"))
            #expect(classifier.classify(CocoaError.error(.fileReadCorruptFile), recorded: recorded, identity: identity) == .volumeUnavailable(name: "Untitled"))
        }

        @Test func theSameVolumeMeansTheItemIsMissing() {
            let failure = classifier(mounted: "ORIGINAL").classify(CocoaError.error(.fileNoSuchFile), recorded: recorded, identity: identity)

            #expect(failure == .missing)
        }

        @Test func withoutAnIdentityTheMountedVolumeCounts() {
            let failure = classifier(mounted: "OTHER").classify(CocoaError.error(.fileNoSuchFile), recorded: recorded)

            #expect(failure == .missing)
        }

        @Test func aVolumeThatDoesNotSayWhichItIsCounts() {
            let failure = classifier(mounted: nil).classify(CocoaError.error(.fileNoSuchFile), recorded: recorded, identity: identity)

            #expect(failure == .missing)
        }

        @Test func anUnmountedVolumeIsUnavailableWhateverItsIdentity() {
            let classifier = FailureClassifier(isVolumeMounted: { _ in false }, volumeUUID: { _ in "ORIGINAL" })

            #expect(classifier.classify(CocoaError.error(.fileNoSuchFile), recorded: recorded, identity: identity) == .volumeUnavailable(name: "Untitled"))
        }

        @Test func theBootVolumeIsNeverAsked() {
            let classifier = FailureClassifier(isVolumeMounted: { _ in true }, volumeUUID: { _ in "OTHER" })
            let recorded = RecordedValues(path: "/Users/me/Gone", volumePath: "/")

            #expect(classifier.classify(CocoaError.error(.fileNoSuchFile), recorded: recorded, identity: identity) == .missing)
        }

        @Test func theServicesClassifierReadsTheMountedVolumesIdentity() {
            let engine = Fixtures.engine()
            engine.mountVolume(at: "/Volumes/Untitled")
            let classifier = Fixtures.service(engine).classifier

            #expect(classifier.volumeUUID("/Volumes/Untitled") == engine.fileIdentity(of: URL(filePath: "/Volumes/Untitled"))?.volumeUUID)
            #expect(classifier.volumeUUID("/Volumes/Untitled") != nil)
            #expect(classifier.classify(CocoaError.error(.fileNoSuchFile), recorded: recorded, identity: identity) == .volumeUnavailable(name: "Untitled"))
        }
    }

    @Test func swiftCocoaErrorsAreClassifiedToo() {
        #expect(classifier.classify(CocoaError(.fileNoSuchFile), recorded: nil) == .missing)
    }

    @Test func aFolderLeftWhereAVolumeWasMountedIsNotProofOfMissing() throws {
        let leftover = FileManager.default.temporaryDirectory.appending(path: "swift-bookmarks-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: leftover) }
        let engine = SystemBookmarkEngine()
        let classifier = FailureClassifier { engine.isVolumeMounted(atPath: $0) }
        let recorded = RecordedValues(path: leftover.appending(path: "Item").path(percentEncoded: false), volumePath: leftover.path(percentEncoded: false), volumeName: "Backup")

        #expect(classifier.classify(cocoa(.fileNoSuchFile), recorded: recorded) == .volumeUnavailable(name: "Backup"))
    }

    @Test func readUnknownWrappingATimeoutTimesOut() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: posix(ETIMEDOUT)])

        #expect(classifier.classify(error, recorded: nil) == .timedOut)
    }

    @Test func readUnknownWrappingNoEntryFollowsTheVolumeRules() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: posix(ENOENT)])
        let recorded = RecordedValues(volumePath: "/Volumes/Backup", volumeName: "Backup")

        #expect(classifier.classify(error, recorded: recorded) == .volumeUnavailable(name: "Backup"))
        #expect(classifier.classify(error, recorded: nil) == .missing)
    }

    @Test func readUnknownWrappingAnUnknownErrorIsStillDenied() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError, userInfo: [NSUnderlyingErrorKey: NSError(domain: "Inner", code: 2)])

        #expect(classifier.classify(error, recorded: nil) == .denied)
    }

    @Test func nestedWrappersAreUnwrappedToTheirCause() {
        let inner = NSError(domain: "Middle", code: 1, userInfo: [NSUnderlyingErrorKey: posix(ETIMEDOUT)])
        let error = NSError(domain: "Outer", code: 1, userInfo: [NSUnderlyingErrorKey: inner])

        #expect(classifier.classify(error, recorded: nil) == .timedOut)
    }

    @Test func missingWhenTheRecordedVolumeHasNoPath() {
        let recorded = RecordedValues(path: "/Volumes/Gone/Item", volumeName: "Gone")

        #expect(classifier.classify(cocoa(.fileNoSuchFile), recorded: recorded) == .missing)
    }
}
