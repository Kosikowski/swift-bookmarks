import Foundation

struct FailureClassifier: Sendable {
    let isVolumeMounted: @Sendable (String) -> Bool
    /// Whether an item exists at a path, `nil` when that can't be told.
    let itemExists: @Sendable (String) -> Bool?
    /// Whether the item with an identity exists anywhere, `nil` when that can't be told.
    let identityExists: @Sendable (FileIdentity) -> Bool?
    /// The UUID of the volume mounted at a path, `nil` when that can't be told.
    let volumeUUID: @Sendable (String) -> String?

    init(
        isVolumeMounted: @escaping @Sendable (String) -> Bool,
        itemExists: @escaping @Sendable (String) -> Bool? = { _ in nil },
        identityExists: @escaping @Sendable (FileIdentity) -> Bool? = { _ in nil },
        volumeUUID: @escaping @Sendable (String) -> String? = { _ in nil }
    ) {
        self.isVolumeMounted = isVolumeMounted
        self.itemExists = itemExists
        self.identityExists = identityExists
        self.volumeUUID = volumeUUID
    }

    /// - Parameter identity: The item's identity as last known, which tells an item that moved
    ///   from a deleted one when the error alone can't.
    func classify(_ error: any Error, recorded: RecordedValues?, identity: FileIdentity? = nil) -> BookmarkFailure {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileNoSuchFileError),
             (NSCocoaErrorDomain, NSFileReadNoSuchFileError):
            return missingOrUnmounted(recorded, identity: identity)
        case (NSCocoaErrorDomain, NSFileReadCorruptFileError):
            guard let recorded else { return .corrupt }
            // Inside the App Sandbox, a security-scoped bookmark to an item that was deleted
            // fails with this code too, not with NSFileNoSuchFileError. Nothing at the recorded
            // path tells a deleted item from a scope key that doesn't match, unless the item
            // moved: then its identity finds it elsewhere, where the system lets us look.
            if let path = recorded.path, itemExists(path) == false {
                if let identity, identityExists(identity) == true {
                    return .needsRegrant
                }
                return missingOrUnmounted(recorded, identity: identity)
            }
            return .needsRegrant
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError),
             (NSCocoaErrorDomain, NSFileWriteNoPermissionError):
            return .denied
        case (NSCocoaErrorDomain, NSFileReadUnknownError):
            // Foundation's generic read error: the sandbox's refusal, unless it wraps a more
            // specific error, such as a network volume's timeout.
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                let nested = classify(underlying, recorded: recorded, identity: identity)
                if case .other = nested {
                    return .denied
                }
                return nested
            }
            return .denied
        case (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EACCES)):
            return .denied
        case (NSPOSIXErrorDomain, Int(ENOENT)):
            return missingOrUnmounted(recorded, identity: identity)
        case (NSPOSIXErrorDomain, Int(ETIMEDOUT)):
            return .timedOut
        default:
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                let nested = classify(underlying, recorded: recorded, identity: identity)
                if case .other = nested {
                    return .other(domain: error.domain, code: error.code)
                }
                return nested
            }
            return .other(domain: error.domain, code: error.code)
        }
    }

    private func missingOrUnmounted(_ recorded: RecordedValues?, identity: FileIdentity?) -> BookmarkFailure {
        guard let recorded, !recorded.isOnBootVolume, let volumePath = recorded.volumePath else {
            return .missing
        }
        guard isVolumeMounted(volumePath) else {
            return .volumeUnavailable(name: recorded.volumeName)
        }
        // Another volume can be mounted where the item's volume was, as two disks with the
        // same name are, one after the other. The item isn't gone then: its volume is.
        if let expected = identity?.volumeUUID, let mounted = volumeUUID(volumePath), mounted != expected {
            return .volumeUnavailable(name: recorded.volumeName)
        }
        return .missing
    }
}
