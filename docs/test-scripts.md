# Test and measurement scripts

Every script in the repository that isn't part of the package's test targets, by folder.
Each script starts with a header that says what it does, how to run it, what it needs and
where its results go. Add a row here with each new script.

The package's own tests are in `Tests/` and run with `swift test`; the sandboxed system tests
are in `IntegrationHost/`, described in its [README](../IntegrationHost/README.md).

## Tools: `scripts/`

| Script | What it does | Needs |
| --- | --- | --- |
| `probe-document-anchor-access.sh` | Builds the sandboxed host app and launches it on its own to ask the App Sandbox whether a document the app can't reach can anchor document-scoped bookmarks. | Xcode, xcodegen, a logged-in session. Works in folders of its own in `~/Downloads` and `/private/tmp`, removed afterwards. |
| `first-simulator.sh` | Prints the identifier of an available simulator, newest runtime first, for `xcodebuild -destination`. CI uses it to run the tests on the iOS simulator. | Xcode with a simulator runtime of the platform. |

## Research experiments: `docs/research/experiments/`

Scripts behind the claims marked **[EXP]** in [the research notes](research/README.md). They
call Apple's bookmark API directly and don't use the package.

| Script | What it checks | Needs |
| --- | --- | --- |
| `main.swift` | Every creation and resolution option, and what renaming, atomic rewriting and deleting the file do to its bookmarks. | A folder to work in; it only touches its own subfolder there. |
| `t2.swift` | Missing files, document-scoped bookmarks, hard links, renamed parents, resource values, timings, alias files, stale refresh. | A folder to work in; it only touches its own subfolder there. |
| `mk.swift` | Writes bookmark files for `sb.swift`. | A folder to work in and an output folder. |
| `sb.swift` | What a sandboxed process can do with the bookmarks `mk.swift` wrote, and how many scopes it can start. | A signed, sandboxed binary. Not run so far; see the research notes. |
| `vol.swift` | Resolving bookmarks to an unplugged volume, with and without mounting. | A removable or network volume. |
| `fr.swift` | Whether Swift can make a file reference URL. | Nothing. |
| `v.swift` | Which bookmark option names an SDK declares. Compile only. | The SDK to check. |

## One-off probes: `test-logs/`

| Folder | What it holds |
| --- | --- |
| [`test-logs/document-anchor-access/`](../test-logs/document-anchor-access/README.md) | The run of `probe-document-anchor-access.sh` that checked the testing fake's anchor rule against the system, and what it settled. |
| [`test-logs/code-review-2026-12/`](../test-logs/code-review-2026-12/README.md) | Three scripts that first showed bugs found in the December 2026 review, with their output and the regression tests that replaced them. |
