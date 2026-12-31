// What it does: nothing at run time. It only has to compile: it shows which bookmark option
// names the SDK of the platform it's built for declares.
// How to run: swiftc -typecheck docs/research/experiments/v.swift (add -sdk and -target for
// another platform, such as the iOS simulator, where .withSecurityScope doesn't exist).
// What it needs: the SDK of the platform to check.
// Where results go: the compiler's diagnostics. Summarised in docs/research/README.md.

import Foundation
let a: URL.BookmarkCreationOptions = [.withSecurityScope]
let b: URL.BookmarkResolutionOptions = [.withoutImplicitStartAccessing]
let c: URL.BookmarkCreationOptions = [.withoutImplicitSecurityScope]
