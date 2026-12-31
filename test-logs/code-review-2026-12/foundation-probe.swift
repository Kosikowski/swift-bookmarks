// One-off probe from the December 2026 code review. Kept for the record; the regression tests
// named in this folder's README now cover what it showed.
//
// What it does: checks five Foundation behaviours the library relies on:
//   1. an AsyncStream whose observer holds its continuation still terminates when its consumer
//      stops (so VolumeEvents doesn't leak observers);
//   2. a Date doesn't survive a JSON round trip with the .iso8601 strategy;
//   3. FileManager.replaceItemAt succeeds for a missing original, creating it, and throws for
//      a symbolic link;
//   4. an atomic write over a symbolic link replaces the link, not its target;
//   5. what standardizedFileURL does to /private paths, "~" and "..".
// How to run, from a scratch folder, since it writes there: swift foundation-probe.swift
// What it needs: macOS, unsandboxed. It creates a folder work-<UUID> in the current folder and
// leaves it there.
// Where results go: standard output. The output of the review's run is in this folder's README.

import Foundation

// 1. AsyncStream kept alive by an observer that holds its continuation
final class Flag: @unchecked Sendable { var terminated = false }
func leakProbe() async {
    let center = NotificationCenter(); let flag = Flag(); let name = Notification.Name("x")
    do {
        let stream = AsyncStream<Int> { c in
            let token = center.addObserver(forName: name, object: nil, queue: nil) { _ in c.yield(1) }
            nonisolated(unsafe) let t = token
            c.onTermination = { _ in flag.terminated = true; center.removeObserver(t) }
        }
        center.post(name: name, object: nil)
        for await _ in stream { break }
    }
    try? await Task.sleep(for: .milliseconds(100))
    print("terminated after consumer stopped and dropped the stream:", flag.terminated)
}
await leakProbe()

// 2. iso8601 round trip
let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
let now = Date()
print("iso8601 round trip equal:", try d.decode(Date.self, from: e.encode(now)) == now)

// 3. replaceItemAt on a missing original and on a symlink
let fm = FileManager.default
let root = URL(filePath: fm.currentDirectoryPath).appending(path: "work-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let missing = root.appending(path: "gone.txt"), rep = root.appending(path: "rep.txt")
try Data("new".utf8).write(to: rep)
do { _ = try fm.replaceItemAt(missing, withItemAt: rep); print("replace missing: SUCCEEDED, exists =", fm.fileExists(atPath: missing.path)) }
catch { print("replace missing: threw", (error as NSError).domain, (error as NSError).code) }

let target = root.appending(path: "target.txt"), link = root.appending(path: "link.txt"), rep2 = root.appending(path: "rep2.txt")
try Data("old".utf8).write(to: target); try fm.createSymbolicLink(at: link, withDestinationURL: target); try Data("new".utf8).write(to: rep2)
do { _ = try fm.replaceItemAt(link, withItemAt: rep2)
  let a = try fm.attributesOfItem(atPath: link.path)[.type] as! FileAttributeType
  print("replace symlink: link is now", a.rawValue, "target holds", try String(contentsOf: target, encoding: .utf8))
} catch { print("replace symlink threw", (error as NSError).domain, (error as NSError).code) }

// 4. atomic write over a symlink
let link2 = root.appending(path: "link2.txt"); try fm.createSymbolicLink(at: link2, withDestinationURL: target)
try Data("atomic".utf8).write(to: link2, options: .atomic)
print("atomic write on symlink: type", (try fm.attributesOfItem(atPath: link2.path)[.type] as! FileAttributeType).rawValue, "target holds", try String(contentsOf: target, encoding: .utf8))

// 5. standardizedFileURL
for p in ["/private/tmp", "/private/var/tmp/nothing", "~/x", "/tmp/a/../b"] {
    print(p, "->", URL(filePath: p).standardizedFileURL.path(percentEncoded: false))
}
