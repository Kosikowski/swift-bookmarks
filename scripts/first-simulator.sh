#!/bin/sh
# What it does: prints the identifier of an available simulator for a platform, the newest
# runtime first, for `xcodebuild -destination "platform=<Platform> Simulator,id=<identifier>"`.
# Used by CI, and useful locally, because simulator names differ between Xcode versions.
#
# How to run:
#   scripts/first-simulator.sh            # an iPhone
#   scripts/first-simulator.sh iOS iPad   # an iPad
#   scripts/first-simulator.sh xrOS       # an Apple Vision Pro
#
# What it needs: Xcode with at least one simulator runtime of the platform installed, and
# python3, which Xcode's command line tools include. It boots nothing and changes nothing.
#
# Where results go: the identifier on standard output. With no matching simulator it prints
# a message to standard error and exits with status 1.
set -eu

platform="${1:-iOS}"
name="${2:-}"
if [ -z "$name" ] && [ "$platform" = "iOS" ]; then
    name="iPhone"
fi

xcrun simctl list devices available --json | python3 -c '
import json, sys

platform, name = sys.argv[1], sys.argv[2]
runtimes = json.load(sys.stdin)["devices"]

def version(runtime):
    # com.apple.CoreSimulator.SimRuntime.iOS-26-2 -> (26, 2)
    return tuple(int(part) for part in runtime.rsplit(".", 1)[-1].split("-")[1:] if part.isdigit())

matching = sorted((r for r in runtimes if r.rsplit(".", 1)[-1].startswith(platform + "-")), key=version, reverse=True)
for runtime in matching:
    for device in runtimes[runtime]:
        if device["name"].startswith(name):
            print(device["udid"])
            sys.exit(0)
sys.stderr.write("No available %s simulator named %s*\n" % (platform, name or ""))
sys.exit(1)
' "$platform" "$name"
