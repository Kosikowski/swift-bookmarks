@testable import Bookmarks
import Foundation
import Testing

/// App Store Connect reads a library's own privacy manifest for the required-reason APIs the
/// library calls; the app's manifest doesn't cover them.
@Suite("Privacy manifest")
struct PrivacyManifestTests {
    func manifest() throws -> [String: Any] {
        let url = try #require(Bundle.module.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: Any])
    }

    func reasons() throws -> [String: [String]] {
        let types = try #require(try manifest()["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasons: [String: [String]] = [:]
        for type in types {
            let category = try #require(type["NSPrivacyAccessedAPIType"] as? String)
            #expect(reasons[category] == nil, "\(category) is declared twice")
            reasons[category] = try #require(type["NSPrivacyAccessedAPITypeReasons"] as? [String])
        }
        return reasons
    }

    @Test func shipsInTheLibrarysBundle() throws {
        #expect(try !manifest().isEmpty)
    }

    @Test func declaresNoTrackingAndNoCollectedData() throws {
        let manifest = try manifest()

        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
    }

    /// `lstat` and `getattrlist` in the engine, on items the user granted.
    @Test func declaresFileMetadataOfGrantedItems() throws {
        #expect(try reasons()["NSPrivacyAccessedAPICategoryFileTimestamp"] == ["3B52.1"])
    }

    /// `UserDefaultsPersistence` and the migration marker, in the app's own defaults or an
    /// app group's suite.
    @Test func declaresUserDefaultsForTheAppAndItsGroup() throws {
        #expect(try reasons()["NSPrivacyAccessedAPICategoryUserDefaults"] == ["CA92.1", "1C8F.1"])
    }

    @Test func declaresNothingTheLibraryDoesNotCall() throws {
        #expect(try Set(reasons().keys) == ["NSPrivacyAccessedAPICategoryFileTimestamp", "NSPrivacyAccessedAPICategoryUserDefaults"])
    }

    @Test func everyReasonHasApplesFormat() throws {
        for reason in try reasons().values.joined() {
            #expect(reason.wholeMatch(of: /[0-9A-F]{4}\.[0-9]/) != nil, "\(reason)")
        }
    }
}
