// What it does: makes plain bookmarks (with an implicit scope) and one without it, to a file
// and a folder, and writes their bytes to files, for sb.swift to resolve inside a sandbox.
// How to run: swift docs/research/experiments/mk.swift <existing folder> <output folder>
// What it needs: macOS, unsandboxed. It works only inside
// <existing folder>/swift-bookmarks-experiment-mk, which it deletes and recreates on each run,
// and prints that path: pass it to sb.swift as the target. The bookmark files go to
// <output folder>: file.bm, dir.bm and file-noimp.bm.
// Where results go: the three .bm files, and "ok" plus the target path on standard output.

import Foundation
// non-sandboxed: create plain bookmarks (implicit scope) and write to files
guard CommandLine.arguments.count > 2 else { print("usage: mk.swift <existing folder> <output folder>"); exit(64) }
// A folder of the experiment's own: the folder passed in is never deleted.
let dir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("swift-bookmarks-experiment-mk")
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let fm = FileManager.default
try? fm.removeItem(at: dir); try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
let f = dir.appendingPathComponent("x.txt"); try! "x".write(to: f, atomically: false, encoding: .utf8)
let sub = dir.appendingPathComponent("sub"); try! fm.createDirectory(at: sub, withIntermediateDirectories: true)
try! "y".write(to: sub.appendingPathComponent("y.txt"), atomically: false, encoding: .utf8)
try! fm.createDirectory(at: out, withIntermediateDirectories: true)
try! f.bookmarkData().write(to: out.appendingPathComponent("file.bm"))
try! dir.bookmarkData().write(to: out.appendingPathComponent("dir.bm"))
try! f.bookmarkData(options: [.withoutImplicitSecurityScope]).write(to: out.appendingPathComponent("file-noimp.bm"))
print("ok")
print("target for sb.swift:", dir.path)
