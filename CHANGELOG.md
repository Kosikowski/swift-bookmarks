# Changelog

## 0.3.0

Fixes from a full review of the package, each with regression tests: a crash and several ways a store could lose or mislabel a record, documents saved to the wrong place, pickers that never answered, and a testing fake that was more forgiving than the App Sandbox.

### Fixed

- **A crash in `AccessRegistry.lease(covering:)`.** When the last lease on the covering item ended at the same moment, the registry locked itself twice or unwrapped `nil`.
- `AccessRegistry.endAll()` and `BookmarkStore.endAllAccess()` now also stop access held through keys that were detached, such as leases on a record that was forgotten or re-granted. `startedScopeCount` counts them.
- A path-only record that got its bookmark is no longer marked unavailable, or dropped, by the late failure of an older attempt for its path.
- A path-only record another process pointed at a new path is no longer overwritten by a resolution of the old path, also with a persistence that doesn't store record state.
- `BookmarkStore.lease(covering:)` skips a stored item that has moved and no longer contains the URL, and tries the next one, instead of returning a lease that doesn't cover it. It also resolves its own bookmark when the only active scope around the URL is one the App Sandbox refused to start.
- A cancelled caller of `add(pathOnly:)`, `add(copyOf:)`, `updateLastKnownPath(_:to:)`, `key(matching:)` or `lease(covering:)` gets `.cancelled`. Before, the cancelled inspection read as "no identity", which could store a duplicate or erase a record's identity.
- Re-granting a key to another item that has no file identity no longer keeps the previous item's identity.
- Validators and the saving of an added or re-granted item are one step within a process: two concurrent adds can't both pass `.noOverlap` or `.noDuplicate`. `requiresSameItemOnRegrant` is checked against the record as it is stored when the re-grant is saved.
- Record dates are kept in whole seconds, which is what the built-in storage formats write. Before, every save made every other record look changed to `updates()` subscribers, and a record read back differed from the one saved.
- `DocumentBookmarks.replaceDocument` fails with `.missing` for a document that is gone, instead of creating a new file at its old path and reporting success, and works for a document opened through a symbolic link.
- `SandboxEnvironment.realHomeDirectory` returns the real home folder on Mac Catalyst too, so `.notTooBroad` checks against it.
- Re-granting a package, such as an `.rtfd` document or an app, offers it as a file. A folders-only picker couldn't select it.
- `DocumentPicker.choose` returns an empty array instead of waiting for ever when its presenter can't present or the picker is dismissed from code, and when the calling task is cancelled.
- `bookmarkRegrant`: after the key is set to `nil`, or to a key without a record, while the importer is up, what the importer reports is dropped and a pick is given up, instead of re-granting the earlier key. The importer is left for the user to close: SwiftUI can't close one from code without it never presenting again, which the integration host now checks. An importer that goes away without reporting counts as cancelled, so its key no longer stays set.
- Several `bookmarkRegrant` and `bookmarkImporter` modifiers on one view each present. Before, only the outermost did, because SwiftUI presents one file importer per view; each now attaches to an invisible view of its own. A plain `fileImporter` applied after them still hides them, as the documentation says.
- `JSONFilePersistence`: a last good copy that can't be used is moved to `<name>.last-good.unusable-<timestamp>` instead of being written over later, and one that can't be read fails the load and leaves every file in place.
- `MigratingPersistence` imports nothing while its base holds records only a newer version can read; the import could have replaced them.
- `UserDefaultsPersistence` fails loading and saving with `.readFailed` while the defaults are still locked because the device hasn't been unlocked since it started (iOS, iPadOS, visionOS). Before, the locked defaults read as "no records", and the store's next change replaced what was stored.
- A missing item on a volume whose mount point another volume has taken fails with `.volumeUnavailable`, not `.missing`, when the record's identity names the original volume.
- With validators, an item that isn't there fails with `.missing`, as it does without them, not with `.refused(.uninspectable)`.
- `BookmarkService.beginAccess(to:)` and `withAccess(to:_:)` fail with `.cancelled` for a task that is already cancelled, giving the grant up.
- `SystemBookmarkEngine.namesAreCaseSensitive(at:)` no longer answers with the boot volume's setting for an item on another volume that it can't see.
- `updateLastKnownPath(_:to:)` with the path a path-only record already has refreshes the record when another file is there now.
- Merging a record with `DuplicateHandling.returnExisting` never moves `lastUsedAt` backwards.
- A change that fails on the stored records, such as `markUsed` for a key another process removed, leaves the store reporting the records as they are stored.

### Added

- The package ships a privacy manifest for the required-reason APIs it calls; see the README.
- `ProtectedDataAvailability`, which `UserDefaultsPersistence(key:suiteName:corruption:protectedData:)` asks whether the defaults can be read. The default asks the system through a small marker file in the app's caches folder, without UIKit; pass your own to use `UIApplication.isProtectedDataAvailable`.
- `FakeBookmarkEngine.isClean` and `BalanceReport.isClean`, `makeAppContainer(at:)`, and `Bool` results from `moveItem(from:to:)` and `removeItem(at:)`.

### Changed

- **`FakeBookmarkEngine` refuses what the App Sandbox refuses**, so tests that passed only because the fake was lenient now fail as the app would. A URL from a reference or alias bookmark starts no access. In a sandboxed environment, replacing an item, reading and writing an alias file, and creating or resolving a document-scoped bookmark need access to the item, the alias location or the anchor document: give a document the app has open its access with `makeAccessibleWithoutGrant(_:)` or a grant. Alias files follow moves and go away with their file, and a mounted volume has a root item.
- Log messages no longer include storage file names and defaults keys as public values.
- Documentation: bounded buffering policies for `updates()` and `evictions()` drop updates silently; a leased record can be evicted; what `timeout` covers; what the built-in formats keep of fields they don't know.
- CI runs the tests on the iOS simulator and as a Mac Catalyst build, and builds the integration host's Mac and iOS apps with their tests.
- The integration host has tests that present the system's file importer, in a sandboxed Mac app and in a new iOS host app, UI tests that cancel and pick in the iOS document picker, and a probe that checked against the App Sandbox that a document the app can't reach can't anchor document-scoped bookmarks. `FakeBookmarkEngine` now fails that case with the system's code, 256.

### Compatibility

Nothing is removed, and every new parameter has a default, so code written for 0.2.1 compiles unchanged. What behaves differently:

- **Tests that use `FakeBookmarkEngine` in a sandboxed environment** now need the access the app would hold. A test that anchors document-scoped bookmarks on a document, replaces a document or reads and writes alias files gives the document or location its access first, with `makeAccessibleWithoutGrant(_:)` or a grant. A lease on a reference or alias bookmark reports `didStartScope == false`.
- **Record dates are whole seconds.** Dates already stored are unchanged; the JSON format and its schema version are the same, and 0.2.1 reads files 0.3.0 writes.
- With validators, an item that isn't there fails with `.missing` where it failed with `.refused(.uninspectable)`.
- `DocumentBookmarks.replaceDocument` fails with `.missing` for a document that is gone, where it created one.
- A cancelled caller of the store methods listed above, and of `beginAccess(to:)`, gets `.cancelled` where the call went ahead.
- `bookmarkRegrant` no longer re-grants the earlier key when its key was cleared while the importer was up.
- On iOS, iPadOS and visionOS, `UserDefaultsPersistence` keeps a small marker file in the app's caches folder, `swift-bookmarks/protected-data-probe`. Pass `protectedData: .always` to do without it.
- Engines of your own that conform to `ItemReplacing` and rely on the default `replaceItem(at:writing:)` get the missing-document and symbolic-link behaviour above.

## 0.2.1

### Changed

- `ItemInspecting.itemExists(withIdentity:)` reads the volume's filesystem ID with `getattrlist` (`ATTR_CMN_FSID`) instead of `statfs`. Apple lists `statfs` among the disk-space APIs an app's privacy manifest has to give a reason for, and none of those reasons covers reading a filesystem ID, so an app using the library had no accurate reason to declare. `getattrlist` is in the file timestamp category, which `itemExists(atPath:)`'s `lstat` already puts an app in. The README says what an app declares for the library.
- The README's installation snippet points at 0.2.1.

## 0.2.0

What an app needs to keep a history of its documents in a `BookmarkStore`, one-shot use of picked items, re-granting on every platform, and fixes found by running the tests on the iOS simulator and inside the App Sandbox.

### Added

- **Path-only records.** `BookmarkStore.add(pathOnly:key:metadata:)` stores an item without a bookmark, when making one failed or the app knows only the path. Leasing the record or refreshing statuses makes the bookmark as soon as the app reaches the item; `regrant(_:with:)` makes one from a grant. Their `data` is `nil`, and `BookmarkRecord.hasBookmark` tells them apart.
- **Eviction policies.** `StorePolicy.eviction` decides which records go past `limit`: `.storeOrder` (the previous behaviour and the default), `.leastRecentlyUsed`, `.goneFirst` (missing, corrupt or in a Trash first, then the least recently used), or `EvictionPolicy(protects:evictsFirst:)` over `EvictionCandidate`. Pinned records are kept while their item isn't gone.
- **Last use and pinning.** `BookmarkRecord.lastUsedAt`, set by adds, re-grants, `markUsed(_:)` and, with `StorePolicy.recordsLastUse`, by leases, except one that joins an active lease; `BookmarkRecord.isPinned`, set with `setPinned(_:for:)` and kept by `add(copyOf:)`. `isInTrash` and `isGone` describe the item as the store last saw it.
- **Eviction reports.** `BookmarkStore.evictions(bufferingPolicy:)`, `nonisolated`, yields a `StoreEviction` (record and reason: `.limit` or `.failure(_:)`) for every record the store removes on its own.
- **Synchronous reads.** `BookmarkStore.snapshot`, a `StoreSnapshot` updated after every load and saved change, before `updates()` reports it.
- `BookmarkStore.updateLastKnownPath(_:to:)`, `forget(where:)`, and `refreshStatuses(includingAvailable:)` to re-check records believed available.
- **One use of a grant.** `BookmarkService.beginAccess(to:)` and `withAccess(to:_:)` use a picked item's access without making a bookmark, balanced, using the grant up.
- **Saving documents with document-scoped bookmarks.** `DocumentBookmarks.replaceDocument(_:)` and `replaceDocument(with:)` replace the anchor atomically and keep the key its bookmarks need, through the new `ItemReplacing` engine protocol.
- **Re-granting on every platform.** `BookmarkStore.regrantWithDocumentPicker(_:from:fileTypes:)` (iOS, visionOS, Mac Catalyst) and the SwiftUI `bookmarkRegrant(of:in:message:prompt:fileTypes:onCompletion:)` modifier, with the same results as `regrantWithOpenPanel`; `regrantConfiguration(for:message:prompt:fileTypes:)` and `regrant(_:withFirstOf:)` for custom pickers.
- `bookmarkImporter` has an `onCancel` callback.
- `FakeBookmarkEngine`: `hostEnvironment`, `clearScriptedFailures(of:)`, `failReplacement(of:with:times:)`, `replaceItem(at:keepingExtendedAttributes:)`, `stripExtendedAttributes(at:)`, `refuseInspection(of:)`, `itemExists(atPath:)`, `itemExists(withIdentity:)` and `calls.replacements`. It models the key of document-scoped bookmarks.
- `ItemInspecting.itemExists(atPath:)` and `itemExists(withIdentity:)`, with default implementations; the second asks `fsgetpath` on macOS.
- Sandboxed system tests in the integration host, system tests with real files on macOS and the iOS simulator, and a disk-image volume test.

### Changed

- `bookmarkImporter` honours the configuration's `directoryURL` everywhere and, on macOS, its `message`, `prompt` and `showsHiddenFiles`. The design document lists what each picker supports.
- `FakeBookmarkEngine()` simulates a sandboxed app on the platform the tests run on, not always a Mac. On a Mac nothing changes.
- The library and the fake spell the security-scope options by their bits, so a fake simulating macOS behaves the same on an iOS host.
- In a sandboxed environment, the fake reports a deleted item behind a security-scoped bookmark with 259, and a document-scoped bookmark resolved against a document without a key with 256, as the system does. A moved anchor keeps its bookmarks working.
- `regrantWithOpenPanel` shares the new helpers; for a path-only record it asks the item at the path whether it's a folder.

### Fixed

- **Deleted items inside the App Sandbox are `.missing`.** The system fails a scoped bookmark to a deleted item with 259 there, which was classified `.needsRegrant`, so `FailureHandling.dropMissing` never dropped it. A 259 with nothing at the recorded path is now `.missing` (or `.volumeUnavailable`), unless a store finds the item elsewhere by its file identity: then it moved and lost its key, and stays `.needsRegrant`.
- The fake's access accounting was unbalanced on the iOS simulator when it simulated macOS, the default: app-scoped bookmarks were taken for implicit ones and their implicit starts never stopped.
- `failResolution(of:with:times: 0)` and `failCreation(of:with:times: 0)` failed once; they now script nothing and clear an earlier script.
- The test targets didn't build for iOS, and a handoff timeout test passed or failed by timing.

### Compatibility

Nothing is removed and every new parameter has a default. Code written for 0.1.0 compiles unchanged, except where it reads `BookmarkRecord.data`, which is now optional: `nil` for a path-only record, so passing a record's bytes to the service needs an unwrap, and `BookmarkRecord.init` takes `BookmarkData?`. Behaviour that changes:

- Engines conforming to `FileSystemEngine` now also conform to `ItemReplacing` and implement `itemExists(atPath:)` and `itemExists(withIdentity:)`. The default implementations use the real file system; an engine that simulates one should override them, as `FakeBookmarkEngine` does.
- Sandboxed apps see `.missing` rather than `.needsRegrant` for deleted items, which changes what `FailureHandling` drops and what an app offers the user. A scope key that doesn't match an item that's still there stays `.needsRegrant`.
- Tests on iOS, visionOS or Mac Catalyst hosts that relied on `FakeBookmarkEngine()` simulating a Mac must pass `environment: SandboxEnvironment(platform: .macOS, isSandboxed: true)`.
- The JSON format keeps its schema version. Records gain optional `lastUsedAt` and `isPinned` fields, which 0.1.0 keeps unread and writes back. Path-only records are written without `data`, so 0.1.0 can't decode them and keeps them verbatim; records with a bookmark are written as before.

## 0.1.0

The first tagged version: `Bookmarks` (every bookmark kind, balanced access leases, stale refresh, typed failures, `BookmarkStore` with pluggable persistence), `BookmarksUI` (open panel, SwiftUI importer and drop) and `BookmarksTesting` (`FakeBookmarkEngine`, `ScriptedPersistence`).
