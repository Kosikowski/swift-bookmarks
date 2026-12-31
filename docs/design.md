# swift-bookmarks — design

Status: implemented, 2026-09-23; extended for 0.2.0 on 2026-09-28 (§16). See §15 for where the code differs from this sketch. Inputs: [research](research/README.md).

## 1. Goals

One package for URL bookmarks, so an app doesn't re-derive the same subtle rules and repeat the same bugs.

- **Every bookmark kind:** app-scoped security-scoped (read-write and read-only), document-scoped, regular (implicit scope) for iOS and for XPC handoff, reference-only (`.withoutImplicitSecurityScope`), and alias files.
- **Every supported platform:** macOS, Mac Catalyst, iOS/iPadOS, visionOS. The platform differences live in the library, not in callers.
- **Correct by construction:** access is a lease that owns the resolved URL instance, balances itself, and can't be rebuilt from a path. Stale refresh happens inside the open scope, exactly once. Unresolvable bookmarks are never silently deleted.
- **Never blocks the main thread or the cooperative pool.** Blocking OS calls run on a dedicated executor.
- **Adoptable without data loss:** an app's existing on-disk format keeps working through a persistence adapter. Bookmark bytes stay plain Apple bookmark data with no wrapper.
- **Testable:** every OS call sits behind one protocol, with fakes that model staleness, hangs, refused scopes and unbalanced access.

### Non-goals
- Cross-device bookmark sync. Bookmarks are machine-bound by design (research §7); apps sync paths or ids.
- File coordination and iCloud downloading beyond thin helpers. The library exposes hooks; the app decides when to coordinate.
- Domain concepts: projects, profiles, onboarding, localised copy.

## 2. Rules the library enforces

Each rule comes from the research or from a failure mode the design is meant to rule out.

| # | Rule | Basis |
|---|---|---|
| R1 | `startAccessing…` returning `false` means "nothing to balance", never an error. Only an I/O failure proves lack of access. | research §5 |
| R2 | Start and stop happen on the **resolved URL instance**. The library never lets callers start a URL rebuilt from a path. | research §5 |
| R3 | One OS `start` per bookmark key, refcounted by the library, not by URL equality. | research §5 (kernel limit) |
| R4 | Stale refresh: start → create → stop, compare-and-swap into storage, keep the id, keep old bytes if re-creation fails, deduplicate concurrent refreshes. | research §4 |
| R5 | A failed resolution never deletes the stored bytes unless the caller's policy says so. Unresolved records survive unrelated writes. | design decision |
| R6 | Resolution uses `.withoutUI` always and `.withoutMounting` unless the caller opts into mounting. | research §6, §8 |
| R7 | Blocking calls run off the main actor and off the cooperative thread pool. | research §8 |
| R8 | Picker URLs are adopted according to their origin: panel and drop URLs are already started (take ownership of one stop); `fileImporter` and document-picker URLs are not (start them). | research §5 |
| R9 | Regular bookmarks on macOS are bearer tokens. The library persists only scoped or reference bookmarks on macOS; regular ones are for in-memory handoff. | research §3, §7 |
| R10 | Directory grants cover their subtree. Prefer one lease on a covering ancestor to many per-file leases. | research §5 (kernel limit) |

## 3. Package layout

```
swift-bookmarks/
  Package.swift              // swift-tools 6.2, Swift 6 mode
  Sources/
    Bookmarks/               // core: kinds, engine, resolution, access, store, persistence
    BookmarksUI/             // NSOpenPanel / fileImporter / document picker / drop intake / re-grant
    BookmarksTesting/        // fakes and assertions for app test targets
  Tests/
    BookmarksTests/          // unit tests over FakeBookmarkEngine
    BookmarksSystemTests/    // real engine, unsandboxed (swift test)
  IntegrationHost/           // sandboxed macOS app + iOS app running scenario checks (see §11)
```

Platforms: macOS 15, Mac Catalyst 18, iOS 18, visionOS 2. macOS 15 is the lowest that gives `Synchronization.Mutex`.

Dependencies: none beyond Foundation, os, Synchronization; `BookmarksUI` adds AppKit/UIKit/SwiftUI and UniformTypeIdentifiers.

## 4. Core types

### 4.1 Bookmark data and kinds

```swift
/// Plain Apple bookmark bytes. Codable as a single `Data` value (base64 in JSON),
/// so it drops into every existing format unchanged.
public struct BookmarkData: Sendable, Hashable, Codable {
    public let rawValue: Data
}

public enum AccessMode: Sendable, Hashable, Codable { case readWrite, readOnly }

public enum BookmarkKind: Sendable, Hashable, Codable {
    /// macOS/Catalyst app-scoped security-scoped bookmark. Resolvable only by this app.
    case appScoped(AccessMode)
    /// macOS document-scoped bookmark to a *file*, anchored on a document file.
    /// Requires the document-scope entitlement.
    case documentScoped(AccessMode)
    /// Regular bookmark that carries access implicitly.
    /// iOS/visionOS persistence; macOS in-memory handoff to helpers only.
    case implicit
    /// Tracks location only, carries no access (`.withoutImplicitSecurityScope`).
    case reference
    /// Alias-file bookmark (`.suitableForBookmarkFile`). No scope.
    case alias

    /// `.appScoped(.readWrite)` on macOS/Catalyst, `.implicit` elsewhere.
    public static var persistentDefault: BookmarkKind { get }
}
```

`BookmarkKind` maps to creation and resolution options in one place (`BookmarkKind.options`), including the invalid combinations from research §2 (e.g. scope + minimal), which are rejected before reaching the OS.

### 4.2 Engine: the only place that calls the OS

```swift
public protocol BookmarkEngine: Sendable {
    func makeBookmark(for url: URL, kind: BookmarkKind, relativeTo document: URL?,
                      includingResourceValuesFor keys: Set<URLResourceKey>) throws -> BookmarkData
    func resolve(_ data: BookmarkData, kind: BookmarkKind, relativeTo document: URL?,
                 policy: ResolutionPolicy) throws -> (url: URL, isStale: Bool)
    func recordedValues(in data: BookmarkData) -> RecordedValues?   // last known path, volume, name
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
    var environment: SandboxEnvironment { get }                     // sandboxed? platform?
}

public struct ResolutionPolicy: Sendable, Hashable {
    public var mounting: Mounting = .never          // .never → .withoutMounting
    public var allowsUI = false                     // false → .withoutUI
    public var implicitStart = false                // false → .withoutImplicitStartAccessing for .implicit
}
```

`SystemBookmarkEngine` is the real implementation. Everything above it is pure logic that tests run against `FakeBookmarkEngine`.

### 4.3 Blocking executor

```swift
public final class BlockingExecutor: Sendable {
    public static let shared: BlockingExecutor   // dedicated concurrent queue, width 4
    public func run<T: Sendable>(timeout: Duration? = nil,
                                 _ work: @Sendable @escaping () throws -> T) async throws -> T
}
```

OS calls can't be cancelled. On timeout the awaiting caller gets `BookmarkFailure.timedOut` while the work finishes in the background; its result is discarded, and single-flight (§6.3) stops a pile-up of hung resolves on the same bookmark. A caller that is already cancelled never enqueues its work. The store's persistence calls run on the same executor but always to completion, so a cancelled caller can't leave memory and disk out of step.

### 4.4 Failures

```swift
public enum BookmarkFailure: Sendable, Hashable {
    case missing                         // NSFileNoSuchFile (4) on a mounted volume
    case volumeUnavailable(name: String?) // 4 while the recorded volume isn't mounted
    case needsRegrant                    // 259 scope-key mismatch / OS key reset / revoked (iOS)
    case denied                          // 256 "disallowed by security policy", EPERM on start/use
    case corrupt                         // 259 on data that fails the recorded-values probe too
    case unsupported(String)             // invalid option combination, missing entitlement
    case timedOut
    case other(code: Int, domain: String)

    /// Keep, re-grant or drop — a suggestion; the store's policy decides.
    public var recommendation: Recommendation { get }
}

public struct BookmarkError: Error, Sendable {
    public let failure: BookmarkFailure
    public let lastKnownPath: String?    // from recordedValues, for UI and re-grant
    public let underlying: (any Error)?
}
```

Errors carry facts for code and logs, not text for users: none of the error types is `LocalizedError`, and apps map `failure` to their own wording (§1 non-goals). `BookmarkFailure` may gain cases, so a `switch` over it needs a `default:` branch, or can switch on `recommendation` instead.

Classification uses the error code **and** `recordedValues` (does the recorded volume path exist?), so a missing volume is `.volumeUnavailable`, not `.missing`.

## 5. Stateless API

For callers that store bookmark bytes inside their own formats.

```swift
public struct BookmarkService: Sendable {
    public init(engine: any BookmarkEngine = SystemBookmarkEngine(),
                executor: BlockingExecutor = .shared, timeout: Duration? = nil)

    public func create(for grant: Grant, kind: BookmarkKind? = nil, …) async throws(BookmarkError) -> BookmarkData
    public func adopt(_ grant: Grant, kind: BookmarkKind? = nil, …) async throws(BookmarkError) -> ResolvedBookmark
    public func resolve(_ data: BookmarkData, kind: BookmarkKind? = nil,
                        policy: ResolutionPolicy = .default) async throws(BookmarkError) -> ResolvedBookmark
    public func availability(of data: BookmarkData, kind: BookmarkKind? = nil) async -> Availability

    // One use of a grant's access, without a bookmark (0.2.0)
    public func beginAccess(to grant: Grant) async throws(BookmarkError) -> AccessLease
    public func withAccess<T>(to grant: Grant, _ body: (URL) async throws -> T) async throws -> T
}

public final class ResolvedBookmark: Sendable {
    public let wasStale: Bool
    /// New bytes when the bookmark was stale and re-creation succeeded; the caller persists them.
    public let refreshedData: BookmarkData?
    /// Set when stale refresh failed. Access still works; keep the old bytes.
    public let refreshError: BookmarkError?
    public var displayPath: String { get }         // for UI only — never for file access
    public func beginAccess() -> AccessLease
}
```

`ResolvedBookmark` deliberately has no public `url`. The URL is reachable only through a lease (R2). The service takes no document anchor: document-scoped bookmarks go through `DocumentBookmarks` (§9.1), so an anchor can't turn another kind into a document-scoped bookmark by accident. The service isn't called `Bookmarks` because a type named like its module breaks module-qualified names such as `Bookmarks.Grant`.

`Availability` is `.available`, `.volumeUnavailable(name)`, `.missing`, `.needsRegrant`, `.unknown`. It resolves with `.withoutMounting` and doesn't start access, so it's cheap enough for tiles and banners.

## 6. Access

### 6.1 Leases

```swift
public final class AccessLease: Sendable {
    /// The resolved URL instance that carries the scope. Derive children with
    /// `appending(path:)`; don't rebuild from `path`.
    public let url: URL
    /// Whether the OS start succeeded. `false` is normal outside the sandbox and for
    /// locations the app already reaches (R1).
    public let didStartScope: Bool
    public func end()          // idempotent; ends on deinit as a safety net
}

extension BookmarkService {
    public func withAccess<T>(to data: BookmarkData, kind: BookmarkKind? = nil,
                              policy: ResolutionPolicy = .default,
                              _ body: (URL) async throws -> T) async throws -> T
}
```

### 6.2 Access registry

`AccessRegistry` is a `Mutex`-protected, synchronous, `Sendable` class, so the main actor and non-isolated code can use it without hopping.

- One OS start per **key**, with an internal refcount of leases (R3). The first lease starts, the last `end()` stops.
- Holds the resolved URL instance for the key so later leases reuse it instead of re-resolving. `lease(for:resolved:)` adopts the scope of a `ResolvedBookmark`, so an implicit start taken during resolution is balanced by the same leases.
- `lease(covering: url, access:)` returns a lease on the deepest already-open ancestor that grants `access` when one exists (R10). It only joins open scopes and never starts one again.
- `startedScopeCount` for diagnostics. Every scope, from any registry or resolved bookmark, is also counted in a process-wide `ScopeLedger`, which logs a warning past a soft limit (default 500) and answers `lease(covering:access:)` across the whole process, because the kernel's limit is per process.
- `endAll()` for termination, ordered after caller-supplied shutdown hooks.
- Leases stay valid while work is in flight: `forget` on the store marks the key for removal and stops access only when the last lease ends.

### 6.3 Single-flight

Concurrent resolves of the same key share one engine call and one refresh. So a double refresh can't mint a new id, and resolves don't pile up when a file watcher fires repeatedly.

## 7. Store

For apps that want the library to own the keyed collection (most of them).

```swift
public actor BookmarkStore<Key: Hashable & Sendable, Metadata: Sendable & Equatable> {
    public init(persistence: some BookmarkPersistence<Key, Metadata>,
                kind: BookmarkKind? = nil,
                policy: StorePolicy = .default,
                service: BookmarkService = .init())

    public func load() async throws(BookmarkStoreError<Key>)          // optional; reads load on first use
    public func reload() async throws(BookmarkStoreError<Key>)        // after another process wrote

    // Adding and re-granting
    public func add(_ grant: Grant, key: Key, metadata: Metadata) async throws -> BookmarkRecord<Key, Metadata>
    public func add(_ grant: Grant, metadata: Metadata) async throws -> BookmarkRecord<Key, Metadata> where Key == BookmarkID
    public func regrant(_ key: Key, with grant: Grant) async throws   // same key and metadata, new bytes
    public func addAndLease(_ grant: Grant, key: Key, metadata: Metadata) async throws -> (record: BookmarkRecord<Key, Metadata>, lease: AccessLease)
        // one resolution: the lease uses the access adopting the grant resolved
    public func add<K, M>(copyOf other: BookmarkRecord<K, M>, key: Key, metadata: Metadata) async throws -> BookmarkRecord<Key, Metadata>
        // moves a record from another store as it is: bytes, kind, identity, status; nothing resolved
    public func forget(_ key: Key) async throws -> Bool

    // Access
    public func lease(_ key: Key) async throws(BookmarkStoreError<Key>) -> AccessLease
    public func lease(covering url: URL) async throws(BookmarkStoreError<Key>) -> AccessLease?
    public func withAccess<T>(to keys: [Key], _ body: ([Key: URL]) async throws -> T) async throws -> T

    // Reading
    public func records() async throws(BookmarkStoreError<Key>) -> [BookmarkRecord<Key, Metadata>]   // includes unresolved ones
    public func record(_ key: Key) async throws -> BookmarkRecord<Key, Metadata>?
    public func key(matching url: URL) async throws -> Key?                  // by file identity, then path
    public func updateMetadata(_ key: Key, _ change: @Sendable (inout Metadata) -> Void) async throws
    public func availability(_ key: Key) async throws -> Availability
    public func refreshStatuses() async throws(BookmarkStoreError<Key>) -> [Key]  // e.g. on volume mount

    // A snapshot, then every change carrying the record as it is after the change.
    public func updates(bufferingPolicy: …= .unbounded) async throws -> AsyncStream<StoreUpdate<Key, Metadata>>

    // 0.2.0 (§16)
    public nonisolated var snapshot: StoreSnapshot<Key, Metadata> { get }          // synchronous
    public nonisolated func evictions(bufferingPolicy: …) -> AsyncStream<StoreEviction<Key, Metadata>>
    public func add(pathOnly url: URL, key: Key, metadata: Metadata) async throws -> BookmarkRecord<Key, Metadata>
    public func updateLastKnownPath(_ key: Key, to url: URL) async throws -> BookmarkRecord<Key, Metadata>
    public func markUsed(_ key: Key) async throws
    public func setPinned(_ isPinned: Bool, for key: Key) async throws
    public func forget(where predicate: @Sendable (BookmarkRecord<Key, Metadata>) -> Bool) async throws -> [Key]
    public func refreshStatuses(includingAvailable: Bool = false) async throws -> [Key]
}

public struct BookmarkRecord<Key, Metadata>: Sendable {   // Codable when Key and Metadata are
    public let key: Key
    public var data: BookmarkData?            // nil for a path-only record
    public var kind: BookmarkKind
    public var lastKnownPath: String
    public var fileIdentity: FileIdentity?    // volume UUID + file id, for duplicate detection
    public var status: RecordStatus           // .ok, .unavailable(BookmarkFailure, since: Date)
    public var createdAt: Date
    public var refreshedAt: Date?
    public var lastUsedAt: Date?              // add, re-grant, markUsed, leases with recordsLastUse
    public var isPinned: Bool                 // eviction keeps it while its item isn't gone
    public var metadata: Metadata
    public var hasBookmark: Bool { get }      // false for a path-only record (nil data)
    public var isInTrash: Bool { get }
    public var isGone: Bool { get }           // .missing, .corrupt or in a Trash
}
```

Store behaviour:

- **Stable identity.** The key never changes. Refresh and re-grant replace `data` under the same key. `BookmarkID` (a UUID wrapper) is provided for apps without their own id.
- **Refresh compare-and-swap.** A refresh only writes if the stored bytes are still the ones that were resolved (R4).
- **Failure policy per store** (`StorePolicy.failureHandling`): `.keep` (default), or drop for specific failures. A store of locations the app can't work without can drop a record that can never come back (`.missing`, `.corrupt`), while a recents list keeps everything. `.corrupt` means bytes that record nothing, and a bookmark that has lost its scope is `.needsRegrant` and kept.
- **Unresolved records are first-class.** They're in `records()` with a status and `lastKnownPath`, and every write includes them (R5).
- **Duplicates by file identity**, not case-insensitive path.
- **Optional ordering and limit** (`StorePolicy.limit`) for recents lists. `StorePolicy.eviction` decides what goes beyond the limit (§16).
- **Validators** run on `add` and `regrant` (§9.3): the policy's for every key, and `validatorsForKey` for checks that depend on the key.
- **Writes are serialised** and the in-memory state only changes after persistence succeeds. The actor is reentrant at the persistence `await`, so an async lock keeps writes in order; reads see the last saved state and never wait for a save.
- **Writes merge with what is stored.** Each change is applied to the records as the persistence holds them at that moment, inside `BookmarkPersistence.update(_:)`, so a host app and its extensions can share one file without overwriting each other. Changes another process saved reach subscribers with the next change, with `reload()`, or continuously through `reload(on: persistence.changes())`.
- **Paths compare as the volume does.** Path fallbacks (duplicates without an identity, `key(matching:)`, covering leases, overlap validators) ignore Unicode normalisation and the `/private` firmlinks, and ignore case where the engine reports that the volume does.

### 7.1 Persistence

```swift
public protocol BookmarkPersistence<Key, Metadata>: Sendable {
    associatedtype Key; associatedtype Metadata
    func load() throws -> [BookmarkRecord<Key, Metadata>]
    func save(_ records: [BookmarkRecord<Key, Metadata>]) throws
    /// Whether load() returns status, identity, path and dates as saved. Defaults to true.
    var storesRecordState: Bool { get }
    /// Read, transform and save as one step. Defaults to load() then save().
    func update(_ transform: ([BookmarkRecord<Key, Metadata>]) -> [BookmarkRecord<Key, Metadata>]?) throws
}
```

Built in:

| Backend | Details |
|---|---|
| `UserDefaultsPersistence(key:suiteName:)` | JSON; quarantines undecodable values to `<key>.corrupted` |
| `JSONFilePersistence(fileURL:)` | atomic writes, `NSFileCoordinator`, `schemaVersion`, `.last-good` copy, `.corrupt-<timestamp>` quarantine |
| `InMemoryPersistence` | tests, previews, screenshot builds |

**Adapters for existing formats.** An app keeps its current format by writing a small `BookmarkPersistence` that maps its stored shape to `BookmarkRecord` and back. Fields the library adds (status, identity, dates) that the old format can't hold start unknown at launch and are learned by resolving; the adapter returns `false` from `storesRecordState`, and the store keeps them in memory for records whose bytes haven't changed, so a write doesn't reset them. This is the compatibility contract: **existing bytes, keys and ids are read and written unchanged.**

`MigratingPersistence` imports legacy records once on load for apps changing format later, and never deletes the legacy value until the migrated value is saved. It requires a `MigrationMarker`, so a store the user empties isn't refilled from legacy data.

The store calls `load()` and `update(_:)` on its own serial executor, one at a time, so adapters can do synchronous I/O and a hung volume on the resolution executor never holds up a save.

**Format evolution.** The built-in JSON format must survive a newer build writing it and an older build reading it, for example an extension on an older library sharing an app group. Kinds, failures and statuses encode as stable string codes. Records decode one at a time: a record this version can't decode is kept verbatim and written back unchanged, fields it doesn't know on a record it can decode are written back with that record, and a status it doesn't know decodes as `.unknown`. A readable record replaces an unreadable one with the same key, so a key never appears twice. `schemaVersion` changes only when the envelope itself changes incompatibly.

## 8. Grants: where URLs come from

```swift
public final class Grant: Sendable {    // used once; balances an unused system start on release
    public let url: URL
    public let origin: Origin
    public enum Origin: Sendable {
        case openPanel, savePanel, appKitDrop, finderOpen   // macOS: already started
        case swiftUIDrop                                    // macOS: already started (host run); Catalyst: the library starts it
        case fileImporter, documentPicker                   // not started
        case implicitBookmark                               // started on resolve
        case alreadyAccessible                              // app already reaches it (unsandboxed, container)
    }
}
```

A grant is an obligation like a lease: adopting or relinquishing it is idempotent, and a grant released without either stops the system's start itself, so ignoring a picker result doesn't leak a scope. Intake follows the pattern recommended by Apple DTS: bookmark the system URL immediately, balance its start according to its origin (R8), resolve the new bookmark, and use only the resolved URL from then on. Whether the system started access depends on where the URL came from, and the integration host verifies each origin (§11).

Save panels return URLs for files that don't exist yet; bookmark creation fails with 260 until the file is written. `Grant.savePanel` bookmarks the parent directory's scope, or defers creation until `commitWrite()`.

A grant can also be used once without a bookmark: `BookmarkService.beginAccess(to:)` gives a lease whose handle takes over the system's start (or starts access when the origin doesn't), and `withAccess(to:_:)` wraps it. The grant is used up like an adopted one, so a picker result is never both leased this way and adopted.

## 9. Scenarios

### 9.1 Document-scoped bookmarks (macOS)
`service.documents(anchoredOn:)` returns a `DocumentBookmarks` that creates and resolves `.documentScoped` bookmarks to files referenced from a document, and is the only API that takes a document anchor. It checks the rules it can up front (targets must be files; the anchor must be a file) and fails with `.unsupported` or `.refused`. A missing document-scope entitlement surfaces as `.denied`, the system's 256, and so do targets in the app's container or temporary folder.

The key of these bookmarks lives in the anchor's `com.apple.security.private.scoped-bookmark-key` extended attribute, which a sandboxed app can't read or write. The integration host verified on macOS 27 (research §3) that a plain atomic write of the anchor loses it, so every bookmark in the document fails with 256 (`.denied`), and bookmarks made afterwards get a new key while the old ones fail with 259 (`.needsRegrant`). In-place writes, moves, copies, `FileManager.replaceItemAt` and `NSDocument`'s safe save keep it. Since the key can't be carried over by hand, the library can't repair a document that lost it; it prevents the loss instead: `DocumentBookmarks.replaceDocument(_:)` replaces the anchor atomically through the engine's `ItemReplacing.replaceItem(at:writing:)`, which writes to a temporary file on the anchor's volume and swaps it in with `replaceItemAt`, keeping the attributes. It runs to completion even when the caller is cancelled, like persistence writes. An app that has already lost the key re-creates its bookmarks from leases it still holds, or asks the user again.

### 9.2 Handoff to helpers and extensions
- `service.handoff.makeToken(for lease: AccessLease) -> BookmarkData` creates an `.implicit` bookmark for sending to an XPC service or login item. It's a bearer token valid until reboot, so it's never persisted (R9).
- `service.handoff.receive(_ data:) -> AccessLease` resolves with implicit start and returns a lease that stops on end.
- With `NSXPCConnection`, sending the lease's `url` directly also carries scope; documented as the alternative.

### 9.3 Validators
`GrantValidator` protocol plus built-ins:

- `.notTooBroad` — rejects `/`, `/Users`, `/Volumes`, the real home and its ancestors
- `.directoryOnly`, `.fileOnly`
- `.noSymlink`
- `.noOverlap(with: store)` — duplicate, parent or child of an existing record
- `.covers(_ target: URL)` (one target per key through `validatorsForKey`)

Validators return typed refusals; the app supplies the copy.

### 9.4 Aliases
`service.aliasFiles.write(aliasTo:at:)` and `service.aliasFiles.resolve(aliasAt:)`. No scope, per research §3.

### 9.5 Environment awareness
`SandboxEnvironment.current` reports sandboxed/unsandboxed and platform. When unsandboxed (direct-distribution builds, test runners), the default kind becomes `.reference` for move tracking only, and `didStartScope == false` is expected. Whether the system starts access for a grant depends on the platform, not on the sandbox, so the sandbox answer only chooses a store's default kind; an app that names its stores' kinds keeps its own edition check.

### 9.6 Volumes
`VolumeEvents` (macOS) is an `AsyncStream` of mount and unmount notifications. `BookmarkStore.refreshStatuses()` re-resolves every record not known to be available, and `refreshStatuses(on:)` does so on every mount until its stream ends or its task is cancelled.

## 10. UI helpers (`BookmarksUI`)

- `OpenPanelPicker.choose(_:attachedTo:) async -> [Grant]` on macOS and `DocumentPicker.choose(_:from:) async -> [Grant]` on iOS, configured by `PickerConfiguration`.
- `.bookmarkImporter(isPresented:configuration:onGrants:onFailure:onCancel:)`: SwiftUI `fileImporter` wrapper that produces `Grant`s with the right origin, and applies the configuration through the `fileDialog…` modifiers.
- `.bookmarkDropDestination(onDrop:)`: drop wrapper with origin `.swiftUIDrop`.
- Re-grant: `BookmarkStore.regrantWithOpenPanel(_:message:prompt:attachedTo:)` (macOS), `regrantWithDocumentPicker(_:from:fileTypes:)` (iOS, visionOS, Mac Catalyst) and `.bookmarkRegrant(of:in:message:prompt:fileTypes:onCompletion:)` (SwiftUI, every platform) open a picker at the record's last known location and call `store.regrant`. All three return the record, `nil` for a cancel, or `BookmarkStoreError`, and share `regrantConfiguration(for:…)` and `regrant(_:withFirstOf:)`. `StorePolicy.requiresSameItemOnRegrant` checks that the user picked the same file identity.

What each picker honours:

| `PickerConfiguration` | `OpenPanelPicker` (macOS) | `DocumentPicker` (iOS, visionOS, Catalyst) | `bookmarkImporter` on macOS | `bookmarkImporter` elsewhere |
|---|---|---|---|---|
| `directoryURL` | ✓ | ✓ | ✓ | ✓ |
| content types, multiple selection | ✓ | ✓ | ✓ | ✓ |
| `message` | ✓ | — | ✓ | — (no message area) |
| `prompt` | ✓ | — | ✓ (confirmation label) | — |
| `showsHiddenFiles` | ✓ | — | ✓ (browser options) | — |
| `canCreateFolders` | ✓ | — | — | — |

The importer passes every option to SwiftUI on every platform; the dashes are where the system picker has nothing to show it with.

## 11. Testing

`BookmarksTesting`:

- `FakeBookmarkEngine`: bookmark bytes are the path; scriptable stale, failure per path (cleared with `clearScriptedFailures(of:)`), hangs with gates, sandboxed/unsandboxed mode. It only accepts `start` on URLs it issued from `resolve` or intake, and records every start and stop. It defaults to a sandboxed app on the host's platform, and reads option bits the same way on every host, so an explicit environment simulates another platform faithfully. It models what the host found about the sandbox: anchor keys and what loses them, and 259 for deleted items behind scoped bookmarks.
- `engine.isBalanced` and `engine.balanceReport` show whether every start has one stop; the report describes outstanding starts, unbalanced stops and starts on unissued URLs, so `#expect(engine.isBalanced, "\(engine.balanceReport)")` fails readably. The package doesn't import `Testing`.
- `engine.grant(_:origin:)` stands in for pickers in UI-flow tests. `InMemoryPersistence` backs previews; `ScriptedPersistence` fails loads and saves on request and can replace its records as another process would.

`IntegrationHost` is a sandboxed macOS app with probes and a hosted test bundle. The tests run inside the sandbox with `xcodebuild test`, on files in the user's Downloads folder, which the host reaches through its `downloads.read-write` entitlement. It exists to answer, on real signed builds, the questions the research couldn't verify:

1. Does `start` on an already-started panel/drop URL return `true` (refcount) or `false`? Is a `.dropDestination(for: URL.self)` URL started? **Answered for drops and Finder opens on macOS** (research §5): both are started; another `start` returns `false` on a drop and `true` on a Finder open; each owes one `stop`.
2. Is the refcount per URL object or per path? Does a URL rebuilt with `URL(filePath:)` lose the scope?
3. Which error does `.withoutMounting` give for an unmounted volume versus a deleted file?
4. Does a read-only app with `.securityScopeAllowOnlyReadAccess` create scoped bookmarks?
5. Does an atomic save next to a file-scoped bookmark need the parent's scope?
6. iOS: does an app extension resolve a regular bookmark created by its host app through an app group?
7. Does the system start access for a folder an `NSItemProvider` hands over in place (`.onDrop` with `loadInPlaceFileRepresentation`)? No `Grant.Origin` covers it yet.
8. Does a document-scoped bookmark survive an atomic save of its anchor? **Answered** (§9.1, research §3): not a plain atomic write; `replaceItemAt` and `NSDocument` keep it.
9. Which failure does a deleted item give inside the sandbox? **Answered** (research §6): 259 for app- and document-scoped bookmarks, 4 for reference bookmarks.

The answers feed back into `Grant` intake and the fake engine, so unit tests stay accurate.

## 12. Concurrency summary

- Public types are `Sendable`. `BookmarkStore` is an actor; `AccessRegistry` stays a `Mutex`-protected class so leases can start and end synchronously from any context.
- Blocking OS calls go through `BlockingExecutor`, never the store's lock and never the main actor (R7).
- After every await, the store re-checks a per-key generation counter, so a `forget` or `regrant` that lands mid-resolve isn't undone. Single-flight is keyed by key and generation, so a caller never joins a resolution of bytes that were replaced.
- Closure parameters are `sending` or `@Sendable` as appropriate; no `@unchecked Sendable` in public API.

## 13. Logging and privacy

`os.Logger` with a subsystem set through `BookmarkLogging.subsystem`, defaulting to the main bundle identifier plus `.bookmarks`. Failure case names are public; paths, volume names and underlying errors are `.private`. The library never logs bookmark bytes.

## 14. Open questions

- **Minimum OS:** raising the floor above macOS 15 would allow dropping some availability checks.
- **Actor vs Mutex for the store.** Settled: the store is an actor, so its reads are `async`.
- **Whether `BookmarksUI` should wrap `NSDocument`/recent documents.** Nothing needs it yet; `recentDocumentURLs` leaks extensions (research §5), so a helper would have to avoid it.

## 15. Implementation notes

Where the code differs from the sketches above:

- **Engine:** the seam is four protocols. `BookmarkEngine` creates and resolves bytes and starts and stops scopes, taking Foundation's option sets rather than kinds and policies; `BookmarkKind` maps itself to options, spelling the security-scope options by their bits so the mapping is the same on every platform (scoped kinds never reach the system on iOS, because `unsupportedReason` rejects them first). `ItemInspecting` answers `itemInfo(at:)`, `fileIdentity(of:)`, `isVolumeMounted(atPath:)`, `itemExists(atPath:)`, `itemExists(withIdentity:)` and `namesAreCaseSensitive(at:)`, `AliasFileAccessing` reads and writes alias files, and `ItemReplacing` replaces an item keeping its extended attributes. Both `itemExists` and `replaceItem` have default implementations, so engines written against 0.1 still conform. `BookmarkService` takes their composition, `FileSystemEngine`; the registry and scopes need only `BookmarkEngine`, and validation only `ItemInspecting`. Engines must not call back into the library, because starts and stops run under its locks.
- **Default kind:** `BookmarkKind.persistentDefault(for:)` takes the environment; the static property uses the current process.
- **Failures:** `BookmarkFailure` also has `.refused(GrantRefusal)` for validator refusals and `.cancelled` for callers that stop waiting. A 259 whose bookmark recorded a path where `itemExists` finds nothing is `.missing` (or `.volumeUnavailable`), because inside the sandbox a deleted item behind a scoped bookmark fails with 259; only a definite "no such file" counts, so a path the sandbox won't let the library check stays `.needsRegrant`. A store also passes the record's file identity: when `itemExists(withIdentity:)` finds the item elsewhere, it moved and lost its key, and the failure is `.needsRegrant`, so the store keeps it. The default implementation asks `fsgetpath` on macOS; where it can't tell, such as when the sandbox refuses, the item reads as `.missing`, as before.
- **Validators** run inside `BookmarkService.adopt` and `create`, while access to the item is held, through `validators:` and `context:` parameters. They inspect items through `BookmarkEngine.itemInfo(at:)`. `.notTooBroad` refuses every top-level folder, other users' homes and second-level system folders as well as the home folder and its ancestors.
- **Grant origins:** `Grant.isStartedBySystem(on:)` takes the platform, so tests can check every platform on one machine.
- **Store:** an actor whose bookkeeping lives in an internal `RecordTable` value type. Errors are `BookmarkStoreError<Key>`. Resolution uses `StorePolicy.mounting` and `StorePolicy.allowsUI`, not a per-call argument; the store never lets resolution start implicit access, so the policy has no field for it. A lease whose record keeps changing during resolution fails with `BookmarkStoreError.changedDuringAccess` rather than `.notFound`. `lease(covering:)` first reuses an active scope anywhere in the process that grants the store's access, then falls back to a shallower stored folder when the deepest one doesn't resolve. The registry is internal; the store exposes `activeLease(for:)`, `activeKeys` and `endAllAccess()`.
- **Grants consumed by helpers:** `DocumentBookmarks.create(for:)` and `AliasFiles.write(aliasTo:at:)` relinquish their grant whether or not they succeed, like `adopt`. `BookmarkService.relinquish(_:)` also takes a sequence, for the rejected items of a multi-item drop or panel.
- **Implicit starts:** a resolved bookmark whose implicit start was never taken over by a lease stops it when released.
- **Save panels:** there is no `commitWrite()`. Callers write the file first, then create or adopt the bookmark.
- **Unsandboxed builds** default to `.reference` bookmarks.
- **System engine:** resource values are read without `URL`'s cache, because cached values hid identity changes after atomic saves.
- **UI:** `OpenPanelPicker`, `DocumentPicker`, `RegrantConfiguration`, `GrantMapping`, `bookmarkImporter`, `bookmarkRegrant` and `bookmarkDropDestination`. The document picker resumes with no grants when it's dismissed without a delegate callback. The SwiftUI re-grant keeps its state in an `@Observable` `RegrantSession`, so everything but handing the importer's callbacks over is tested without presenting UI.
- **Integration host:** `IntegrationHost/` is an XcodeGen project with interactive probes and a hosted Swift Testing bundle that runs in the sandbox; see its README.

## 16. Document histories (0.2.0)

An app's "document identity" store — a stable key per document for its own data, the last path, a bookmark when it can make one, last use, a keep flag, a limit with a gone-first eviction and a synchronous view for its UI — is a `BookmarkStore` with a policy. The decisions:

- **Path-only records have no bytes.** `BookmarkRecord.data` is optional, `nil` for them, so code that hands a record's bytes to the service has to handle the case; `hasBookmark` says the same. Empty bytes, which no bookmark has, count as `nil` when a record is created or decoded. They are written without `data`, so a version that predates them can't decode them and keeps them verbatim (§7.1) instead of resolving empty bytes into `.corrupt`. A path-only record takes the store's kind when it's added and keeps it, like a record with a bookmark, and a store refuses one of kind `.implicit` on macOS, from `add(copyOf:)` or from its persistence, as it refuses implicit bookmarks; leasing it or refreshing statuses creates a bookmark from the path as an `.alreadyAccessible` grant (which succeeds only while the app reaches the item) and commits it only if the record wasn't changed meanwhile, like a refresh. A missing item on an unmounted `/Volumes` disk is `.volumeUnavailable`, not `.missing`, so eviction doesn't take it for gone.
- **Eviction is a policy value, not a callback into the app.** `EvictionPolicy` protects some records and orders the rest, from an `EvictionCandidate` that describes a record without its generic key; `.storeOrder` (the old behaviour, still the default), `.leastRecentlyUsed` and `.goneFirst` are built in. It runs inside the store's save, so it can't do I/O and uses what the store knows: statuses from the last resolution (`refreshStatuses(includingAvailable:)` refreshes them all) and the last path for the Trash. The keep flag is stored (`isPinned`) rather than asked of the app, so the policy never calls app code under the store's lock and the flag survives relaunches; every built-in policy keeps a pinned record while its item isn't gone.
- **Removals the app didn't ask for are reported.** `evictions()` is `nonisolated`, so an app subscribes right after creating the store, before any add, and it reports limit evictions and records `FailureHandling` drops, with the record and the reason. `forget(_:)` isn't reported: the app knows.
- **Last use is opt-in for leases.** Adds, re-grants and `markUsed(_:)` set `lastUsedAt` as part of a write they make anyway; a lease sets it only with `StorePolicy.recordsLastUse`, because it costs a save per lease.
- **The synchronous read is a published snapshot.** `snapshot` is a `Mutex`-guarded `StoreSnapshot`, replaced after each load and saved change and before subscribers hear of the change. The actor stays the only writer; readers never block on a save.
- **`lastKnownPath` is the app's to set too.** `updateLastKnownPath(_:to:)` is a hint for a bookmarked record until the bookmark next resolves, which always writes the resolved path; for a path-only record it's where the store looks, so its identity is read again, its status forgotten and in-flight upgrades of the old path discarded.
