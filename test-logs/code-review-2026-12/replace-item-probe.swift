// One-off probe from the December 2026 code review. Kept for the record; the regression tests
// named in this folder's README now cover what it showed.
//
// What it does: runs the library's old default ItemReplacing.replaceItem(at:writing:), copied
// here as it was before the fix, on a document that doesn't exist and on one reached through a
// symbolic link.
// How to run, from a scratch folder, since it writes there: swift replace-item-probe.swift
// What it needs: macOS, unsandboxed. It creates a folder work2-<UUID> in the current folder
// and leaves it there.
// Where results go: standard output. The output of the review's run is in this folder's README.

import Foundation
let fm = FileManager.default
func replaceItem(at url: URL, writing write: (URL) throws -> Void) throws {
    let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
    defer { try? fm.removeItem(at: folder) }
    let replacement = folder.appending(path: url.lastPathComponent)
    try write(replacement)
    _ = try fm.replaceItemAt(url, withItemAt: replacement)
}
let root = URL(filePath: fm.currentDirectoryPath).appending(path: "work2-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let missing = root.appending(path: "Gone.pages")
do { try replaceItem(at: missing) { try Data("x".utf8).write(to: $0) }; print("missing document: SUCCEEDED, created =", fm.fileExists(atPath: missing.path)) }
catch { print("missing document threw", (error as NSError).domain, (error as NSError).code) }
let target = root.appending(path: "Real.pages"), link = root.appending(path: "Link.pages")
try Data("old".utf8).write(to: target); try fm.createSymbolicLink(at: link, withDestinationURL: target)
do { try replaceItem(at: link) { try Data("x".utf8).write(to: $0) }; print("symlink ok") }
catch { print("symlink document threw", (error as NSError).domain, (error as NSError).code) }
