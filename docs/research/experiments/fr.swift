// What it does: checks whether a file URL can be turned into a file reference URL from Swift,
// through the Swift overlay and through the Objective-C selector.
// How to run: swift docs/research/experiments/fr.swift
// What it needs: macOS, unsandboxed. Reads /etc/hosts, writes nothing.
// Where results go: standard output. Summarised in docs/research/README.md, marked [EXP].

import Foundation
let r = (URL(fileURLWithPath: "/etc/hosts") as NSURL).fileReferenceURL()
print(type(of: r), r?.absoluteString ?? "nil", (r as NSURL?)?.isFileReferenceURL() ?? false)
let raw = NSURL(fileURLWithPath: "/etc/hosts").perform(#selector(NSURL.fileReferenceURL))?.takeUnretainedValue() as? NSURL
print("raw NSURL:", raw?.absoluteString ?? "nil", raw?.isFileReferenceURL() ?? false)
