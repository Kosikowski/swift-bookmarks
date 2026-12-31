# Document anchors the app can't reach

`FakeBookmarkEngine` refuses to create or resolve a document-scoped bookmark when the test
holds no access to the anchor document. This is the run that checked that rule against the
App Sandbox. The integration host's hosted tests can't, because Xcode lets them read every
path, so the sandboxed app is launched on its own by
[`scripts/probe-document-anchor-access.sh`](../../scripts/probe-document-anchor-access.sh),
whose header says how it works and what it needs. The probe itself is
`IntegrationHost/Sources/AnchorProbe.swift`.

## Result

macOS 26.6, Swift 6.4, the host app ad-hoc signed with its usual entitlements (App Sandbox,
user-selected and Downloads read-write, app-scope and document-scope bookmarks):

```
[prepare] sandboxed: true
[prepare] reading the outside document directly: refused (NSCocoaErrorDomain 257)
[prepare] creating a bookmark anchored on a document the app reaches: ok
[prepare] creating a bookmark anchored on a document the app can't reach: FAILED as .denied (underlying NSCocoaErrorDomain 256)
[resolve] reading the moved document directly: refused (NSCocoaErrorDomain 257)
[resolve] resolving against a copy of the document the app reaches (control): ok, the target
[resolve] resolving against the document, moved where the app can't reach it: FAILED as .denied (underlying NSCocoaErrorDomain 256)
```

## What it settled

- The premise holds: the app can't read the outside document at all (257).
- Creating a bookmark anchored on a document the app can't reach fails, with
  `NSFileReadUnknownError` (256), which the library classifies as `.denied`.
- Resolving a bookmark against its own document, once that is out of the app's reach, fails
  the same way. The control shows the bookmark and its key were fine: a copy of the document
  inside the app's reach resolves it.

The fake had the rule right and the code wrong: it answered 513 and 257. It now answers 256
for both, and `FakeFidelityTests` pins the codes and the `.denied` an app sees.
