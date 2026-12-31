#!/bin/sh
# What it does: asks the App Sandbox whether an app can use a document it holds no access to
# as the anchor of document-scoped bookmarks, both to create one and to resolve one. It is
# the rule FakeBookmarkEngine applies in tests ("creating or resolving a document-scoped
# bookmark needs access to the anchor document"), checked against the system.
#
# The integration host's hosted tests can't check it, because Xcode lets hosted tests read
# every path. This builds the sandboxed host app and launches it on its own, twice:
#   prepare  the app makes a document, a target and a bookmark anchored on the document in
#            a folder in ~/Downloads, and tries to anchor a bookmark on a document this
#            script made outside the app's reach;
#   resolve  after this script copied the document (the copy keeps the bookmarks' key) and
#            moved the original out of the app's reach, the app resolves the bookmark against
#            the copy, as a control, and against the moved original.
#
# How to run, from the repository root:
#   scripts/probe-document-anchor-access.sh
#
# What it needs: macOS, Xcode, xcodegen (brew install xcodegen), and a logged-in session,
# since it launches an app. The app appears in the Dock for a moment each time. It works in
# ~/Downloads/swift-bookmarks-anchor-probe-<pid> and
# /private/tmp/swift-bookmarks-anchor-probe-<pid>, and removes both when it ends. The build
# goes to a temporary derived-data folder, also removed.
#
# Where results go: the app's findings on standard output. The run kept in the repository is
# in test-logs/document-anchor-access/README.md.
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$HOME/Downloads/swift-bookmarks-anchor-probe-$$"
outside="/private/tmp/swift-bookmarks-anchor-probe-$$"
derived="$(mktemp -d /private/tmp/swift-bookmarks-anchor-probe-build.XXXXXX)"
trap 'rm -rf "$work" "$outside" "$derived"' EXIT

mkdir -p "$work" "$outside"
printf 'outside' > "$outside/Outside.plan"

echo "Building the integration host..." >&2
(cd "$root/IntegrationHost" && xcodegen generate >/dev/null && \
    xcodebuild build -scheme BookmarksIntegrationHost -destination 'platform=macOS' \
        -derivedDataPath "$derived" >"$derived/build.log" 2>&1) || {
    tail -20 "$derived/build.log" >&2
    exit 1
}
app="$derived/Build/Products/Debug/BookmarksIntegrationHost.app"

# -n: a new instance, -W: wait for it to exit, -g: don't bring it to the front.
open -n -W -g "$app" --args --anchor-probe prepare "$work" "$outside/Outside.plan"

# cp keeps extended attributes, where the bookmarks' key is; mv keeps the file itself.
cp "$work/Anchor.plan" "$work/Copy.plan"
mv "$work/Anchor.plan" "$outside/Moved.plan"

open -n -W -g "$app" --args --anchor-probe resolve "$work" "$outside/Moved.plan"

cat "$work/results.txt"
