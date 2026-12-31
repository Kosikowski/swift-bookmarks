// One-off harness from the December 2026 code review. Kept for the record; the regression tests
// named in this folder's README now cover what it showed.
//
// What it does: three modes, chosen by the first argument:
//   count   counts how often .lazy.compactMap { }.first runs its closure for one element (2);
//   detach  leases a key, detaches it and calls endAll(), then prints whether the lease is
//           still active;
//   race    ends the last lease on a folder on one thread while another asks for covering
//           leases, three million times. Against the code before the fix this crashed the
//           process within the first iterations.
// How to run: it isn't a package target, and it must keep the name main.swift, since it has
// top-level code. Compile it together with the library's sources, from
// the repository root:
//   swiftc -O -o /tmp/registry-race $(find Sources/Bookmarks -name '*.swift') \
//       test-logs/code-review-2026-12/registry-race/main.swift
//   /tmp/registry-race race
// It uses internal API, which is why it compiles with the sources instead of importing the
// module. To see the crash, check out the commit before the fix.
// What it needs: macOS, unsandboxed. Writes nothing.
// Where results go: standard output and standard error; a crash leaves a report in
// ~/Library/Logs/DiagnosticReports.

import Foundation
import Synchronization

struct E: BookmarkEngine {
    var environment: SandboxEnvironment { .init(platform: .macOS, isSandboxed: false) }
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions, includingResourceValuesFor keys: Set<URLResourceKey>, relativeTo document: URL?) throws -> BookmarkData { BookmarkData(Data()) }
    func resolve(_ data: BookmarkData, options: URL.BookmarkResolutionOptions, relativeTo document: URL?) throws -> (url: URL, isStale: Bool) { (URL(filePath: "/a"), false) }
    func recordedValues(in data: BookmarkData) -> RecordedValues? { nil }
    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}

let mode = CommandLine.arguments[1]
let registry = AccessRegistry<String>(engine: E(), ledger: ScopeLedger())
let url = URL(filePath: "/a/b")
switch mode {
case "count":
    var calls = 0
    let r = [1].lazy.compactMap { (x: Int) -> Int? in calls += 1; return x }.first
    print("transform calls for .lazy.compactMap.first:", calls, r as Any)
case "detach":
    let lease = registry.lease(for: "k", url: url)
    registry.detach("k")
    registry.endAll()
    print("after detach+endAll: isActive =", lease.isActive, "ledger =", registry.ledger.startedScopeCount)
case "race":
    let done = Atomic(false)
    let t = Thread {
        while !done.load(ordering: .relaxed) {
            let l = registry.lease(for: "k", url: url)
            for _ in 0..<Int.random(in: 0..<200) { _ = l.isActive }
            l.end()
        }
    }
    t.start()
    for i in 0..<3_000_000 {
        registry.lease(covering: url)?.end()
        if i % 500_000 == 0 { FileHandle.standardError.write(Data("iter \(i)\n".utf8)) }
    }
    done.store(true, ordering: .relaxed)
    print("race survived")
default: break
}
