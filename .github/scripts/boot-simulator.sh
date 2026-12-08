#!/bin/sh
# Boots the simulator that the tests run on and waits until it has finished booting, so the first-boot work (such as data
# migration) doesn't count against the test timeouts. Writes the device's UDID to the step output `udid`.
#
# The device is taken from the runtime that matches the selected Xcode's SDK: the runner image also has older runtimes with
# devices of the same name, and `OS=latest` in a destination can resolve differently in fastlane and xcodebuild.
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
runtime="com.apple.CoreSimulator.SimRuntime.$platform-$(echo "$sdk_version" | tr . -)"
udid=$(xcrun simctl list devices available -j \
    | jq -r --arg runtime "$runtime" --arg device "$device" '.devices[$runtime][]? | select(.name == $device) | .udid' \
    | head -n 1)

if [ -z "$udid" ]; then
    echo "No available \"$device\" simulator on $runtime. Installed runtimes:" >&2
    xcrun simctl list runtimes >&2
    exit 1
fi

echo "Booting \"$device\" on $runtime ($udid)"
# -b boots the device if it isn't booted yet, so this also works when it already is.
xcrun simctl bootstatus "$udid" -b
echo "udid=$udid" >> "$GITHUB_OUTPUT"
