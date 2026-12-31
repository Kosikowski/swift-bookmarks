import Foundation

/// Whether data the system keeps locked until the device is first unlocked can be read now.
///
/// On iOS, iPadOS and visionOS an app can be launched in the background before the user has
/// unlocked the device since it started, such as for a location event or a push. Its
/// `UserDefaults` then read as empty, although nothing was lost. A store that loaded them
/// would start empty, and its next change would replace the stored records with only the new
/// ones. ``UserDefaultsPersistence`` asks here first and fails loading instead, so the store
/// loads again later, when the data is there.
public struct ProtectedDataAvailability: Sendable {
    private let check: @Sendable () -> Bool

    /// Creates an answer from a closure, such as one that reads
    /// `UIApplication.isProtectedDataAvailable` on the main actor and keeps the result, or a
    /// fixed answer in tests.
    public init(_ isAvailable: @escaping @Sendable () -> Bool) {
        check = isAvailable
    }

    /// Whether the data can be read now.
    public var isAvailable: Bool { check() }

    /// Always available: the Mac, where nothing is locked this way, and tests.
    public static let always = ProtectedDataAvailability { true }

    /// What the system says, without UIKit, so it also works in app extensions.
    ///
    /// On the Mac the data is always available. Elsewhere the answer comes from a small file
    /// the library keeps in the app's caches folder with the same protection as the defaults,
    /// "until first user authentication": when that file exists and the system refuses to
    /// read it, the device hasn't been unlocked. Anything else counts as available, so a
    /// problem with the file never keeps a store from loading.
    public static let system: ProtectedDataAvailability = {
        #if os(macOS)
        return .always
        #else
        return ProtectedDataAvailability {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return true }
            return probe(marker: caches.appending(path: "swift-bookmarks/protected-data-probe"))
        }
        #endif
    }()

    /// Reads the marker file, making it when it's missing, and reports `false` only when the
    /// system refuses to read a marker that exists.
    static func probe(
        marker: URL,
        read: (URL) throws -> Data = { try Data(contentsOf: $0) },
        create: (URL) throws -> Void = ProtectedDataAvailability.createMarker
    ) -> Bool {
        do {
            _ = try read(marker)
            return true
        } catch {
            if isMissingFile(error) {
                // Not made yet, or the system cleared the caches. Made now for next time;
                // whether that works says nothing certain about the lock.
                try? create(marker)
                return true
            }
            return !isRefusal(error)
        }
    }

    static func createMarker(at marker: URL) throws {
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("swift-bookmarks".utf8).write(to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func isMissingFile(_ error: any Error) -> Bool {
        matches(error, cocoa: [NSFileReadNoSuchFileError, NSFileNoSuchFileError], posix: [ENOENT])
    }

    private static func isRefusal(_ error: any Error) -> Bool {
        matches(error, cocoa: [NSFileReadNoPermissionError], posix: [EPERM, EACCES])
    }

    private static func matches(_ error: any Error, cocoa: [Int], posix: [Int32]) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, cocoa.contains(error.code) { return true }
        if error.domain == NSPOSIXErrorDomain, posix.contains(Int32(error.code)) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return matches(underlying, cocoa: cocoa, posix: posix)
        }
        return false
    }
}
