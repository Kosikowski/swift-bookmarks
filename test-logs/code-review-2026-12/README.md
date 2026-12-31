# Code review probes, December 2026

One-off scripts written during a full review of the package to confirm three of its findings
before fixing them. Each finding now has regression tests in the package, so these scripts
are a record of how the problem was first shown, not something to run regularly. Each
script's header says what it does, how to run it, what it needs and where its results go.

| Script | What it showed | Regression tests that replace it |
| --- | --- | --- |
| `foundation-probe.swift` | A `Date` doesn't survive a JSON round trip with the `.iso8601` strategy; `FileManager.replaceItemAt` creates a missing original and throws for a symbolic link; a stream whose observer holds its continuation still terminates. | `RecordDateTests`, `ReplacingTests` (system tests), `VolumeEventsTests` |
| `replace-item-probe.swift` | The library's old default `replaceItem(at:writing:)` reported success for a document that didn't exist, creating it, and failed for a document reached through a symbolic link. | `ReplacingTests`: `replacingAMissingItemFailsAndCreatesNothing`, `aDocumentThatWasMovedAwayIsReportedMissing`, `replacingThroughASymbolicLinkReplacesItsTargetAndKeepsTheLink` |
| `registry-race/main.swift` | `AccessRegistry.lease(covering:)` crashed the process when the last lease on the item ended at the same moment, and `endAll()` left a detached scope active. | `AccessRegistryTests`: `coveringLeasesRaceWithTheLastLeaseEnding`, `endAllStopsDetachedLeases` |

## Results

Run on macOS 26.6 with Swift 6.4, unsandboxed.

`foundation-probe.swift`, before and after the fixes (it tests Foundation, not the library):

```
terminated after consumer stopped and dropped the stream: true
iso8601 round trip equal: false
replace missing: SUCCEEDED, exists = true
replace symlink threw NSCocoaErrorDomain 4
atomic write on symlink: type NSFileTypeRegular target holds old
/private/tmp -> /tmp
/private/var/tmp/nothing -> /private/var/tmp/nothing
~/x -> <home folder>/x
/tmp/a/../b -> /tmp/b
```

`replace-item-probe.swift`, which holds a copy of the code as it was before the fix:

```
missing document: SUCCEEDED, created = true
symlink document threw NSCocoaErrorDomain 4
```

`registry-race/main.swift`, compiled with the library's sources:

| Mode | Before the fix | After the fix |
| --- | --- | --- |
| `count` | `transform calls for .lazy.compactMap.first: 2` | the same; it tests the standard library |
| `detach` | `isActive = true` | `after detach+endAll: isActive = false ledger = 0` |
| `race` | crashed in the first iterations with `BUG IN CLIENT OF LIBPLATFORM: Trying to recursively lock an os_unfair_lock` | `race survived` after three million iterations |
