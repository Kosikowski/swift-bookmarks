import Bookmarks
import Foundation

/// Whether the App Sandbox lets an app use a document it holds no access to as the anchor of
/// document-scoped bookmarks: the rule `FakeBookmarkEngine` applies in tests.
///
/// Hosted tests can't answer it, because Xcode lets them read every path. This runs when the
/// app is launched on its own with `--anchor-probe`, as `scripts/probe-document-anchor-access.sh`
/// does, and writes what it finds to `results.txt` in the work folder.
enum AnchorProbe {
    /// Runs the probe and exits when the app was launched for it. Returns otherwise.
    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--anchor-probe"), arguments.count > flag + 3 else { return }
        let step = arguments[flag + 1]
        let work = URL(filePath: arguments[flag + 2], directoryHint: .isDirectory)
        let outside = URL(filePath: arguments[flag + 3])
        Task {
            var lines: [String] = []
            switch step {
            case "prepare": lines = await prepare(in: work, outsideAnchor: outside)
            case "resolve": lines = await resolve(in: work, movedAnchor: outside)
            default: lines = ["unknown step \(step)"]
            }
            let results = work.appending(path: "results.txt")
            let existing = (try? String(contentsOf: results, encoding: .utf8)) ?? ""
            try? Data((existing + lines.map { "[\(step)] \($0)\n" }.joined()).utf8).write(to: results)
            exit(0)
        }
    }

    private static func describe(_ error: any Error) -> String {
        if let error = error as? BookmarkError {
            let underlying = error.underlying.map { " (underlying \(($0 as NSError).domain) \(($0 as NSError).code))" } ?? ""
            return "FAILED as .\(error.failure)\(underlying)"
        }
        let error = error as NSError
        return "FAILED \(error.domain) \(error.code)"
    }

    private static func directRead(of url: URL) -> String {
        do {
            _ = try Data(contentsOf: url)
            return "allowed"
        } catch {
            return "refused (\((error as NSError).domain) \((error as NSError).code))"
        }
    }

    /// Makes a document, a target and a bookmark anchored on the document, and tries to anchor
    /// another bookmark on a document outside the app's reach.
    private static func prepare(in work: URL, outsideAnchor: URL) async -> [String] {
        var lines: [String] = []
        let service = BookmarkService(timeout: .seconds(10), ledger: ScopeLedger())
        let anchor = work.appending(path: "Anchor.plan")
        let target = work.appending(path: "target.png")
        do {
            try Data("anchor".utf8).write(to: anchor)
            try Data("target".utf8).write(to: target)
        } catch {
            return ["could not write the work files: \(describe(error))"]
        }
        lines.append("sandboxed: \(SandboxEnvironment.current.isSandboxed)")
        lines.append("reading the outside document directly: \(directRead(of: outsideAnchor))")

        do {
            let data = try await service.documents(anchoredOn: anchor).create(for: Grant(url: target, origin: .alreadyAccessible))
            try data.rawValue.write(to: work.appending(path: "bookmark.bin"))
            lines.append("creating a bookmark anchored on a document the app reaches: ok")
        } catch {
            lines.append("creating a bookmark anchored on a document the app reaches: \(describe(error))")
        }

        do {
            _ = try await service.documents(anchoredOn: outsideAnchor).create(for: Grant(url: target, origin: .alreadyAccessible))
            lines.append("creating a bookmark anchored on a document the app can't reach: ok")
        } catch {
            lines.append("creating a bookmark anchored on a document the app can't reach: \(describe(error))")
        }
        return lines
    }

    /// Resolves the bookmark against its document after the script moved the document out of
    /// the app's reach, and against a copy that stayed, as a control.
    private static func resolve(in work: URL, movedAnchor: URL) async -> [String] {
        var lines: [String] = []
        let service = BookmarkService(timeout: .seconds(10), ledger: ScopeLedger())
        guard let bytes = try? Data(contentsOf: work.appending(path: "bookmark.bin")) else {
            return ["no bookmark from the prepare step"]
        }
        let data = BookmarkData(bytes)
        lines.append("reading the moved document directly: \(directRead(of: movedAnchor))")

        for (label, anchor) in [
            ("a copy of the document the app reaches (control)", work.appending(path: "Copy.plan")),
            ("the document, moved where the app can't reach it", movedAnchor),
        ] {
            do {
                let resolved = try await service.documents(anchoredOn: anchor).resolve(data)
                lines.append("resolving against \(label): ok, \(resolved.displayPath.hasSuffix("target.png") ? "the target" : resolved.displayPath)")
            } catch {
                lines.append("resolving against \(label): \(describe(error))")
            }
        }
        return lines
    }
}
