#!/bin/sh
# Boots the simulator the tests run on and waits until it has finished booting, so first-boot work doesn't count against
# the test timeouts. Writes the device's UDID to the step output `udid`.
#
# The runner image has devices with the same name on more than one runtime (for example iPhone 18 Pro on iOS 27.0 and
# iOS 27.2), and a point release of Xcode can ship without its own simulator runtime. So the device is taken from the
# newest available runtime that isn't newer than the selected Xcode's simulator SDK.
#
# Usage: boot-simulator.sh <iOS|tvOS> <device name>
set -eu

platform="$1"
device="$2"

case "$platform" in
    iOS) sdk=iphonesimulator ;;
    tvOS) sdk=appletvsimulator ;;
    *) echo "Unsupported platform: $platform" >&2; exit 1 ;;
esac

sdk_version=$(xcrun --sdk "$sdk" --show-sdk-version)
udid=$(xcrun simctl list -j | jq -r --arg platform "$platform" --arg sdk "$sdk_version" --arg device "$device" '
    def version: split(".") | map(tonumber);
    . as $list
    | [$list.runtimes[] | select(.platform == $platform and .isAvailable and (.version | version) <= ($sdk | version))]
    | sort_by(.version | version) | reverse
    | map(.identifier as $runtime | $list.devices[$runtime][]? | select(.isAvailable and .name == $device) | .udid)
    | first // empty')

if [ -z "$udid" ]; then
    echo "No available \"$device\" simulator on a $platform runtime up to $sdk_version. Installed runtimes:" >&2
    xcrun simctl list runtimes >&2
    exit 1
fi

echo "Booting \"$device\" ($udid), $platform SDK $sdk_version"
# -b boots the device if it isn't booted yet, then waits until it has finished booting.
xcrun simctl bootstatus "$udid" -b
echo "udid=$udid" >> "$GITHUB_OUTPUT"
