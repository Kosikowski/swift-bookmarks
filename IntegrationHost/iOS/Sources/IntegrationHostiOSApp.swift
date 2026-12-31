import SwiftUI

/// An empty iOS app for the tests in `iOS/Tests` to run in: SwiftUI's file importer needs a
/// running app with a window scene, which a package's test runner doesn't have.
@main
struct IntegrationHostiOSApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Bookmarks Integration Host")
        }
    }
}
