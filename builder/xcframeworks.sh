#!/bin/bash

#######################################################
# xcframework builder script for tealium-swift
#######################################################

# variable declarations
XCFRAMEWORK_PATH="tealium-xcframeworks"
ZIP_PATH="tealium.xcframework.zip"
CERTIFICATE="Apple Distribution: Tealium (XC939GDC9P)"

# zip all the xcframeworks
function zip_xcframeworks {
    if [[ -d "${XCFRAMEWORK_PATH}" ]]; then
        ditto -ck --rsrc --sequesterRsrc --keepParent "${XCFRAMEWORK_PATH}" "${ZIP_PATH}" 
        rm -rf "${XCFRAMEWORK_PATH}"
    fi
}

# Fails if any slice or architecture binds an override_ symbol to TealiumCore. These are the swift50/swift51 back-deployment
# shims, which the linker adds when the minimum OS predates the Swift 5.0/5.1 runtime. TealiumCore 2.12.2 - 2.16.0 exported them,
# so frameworks built against those versions bound the shims to TealiumCore. From 2.17.0 they aren't exported, and dyld aborts
# at launch with "Symbol not found" (MT-2534).
function verify_no_override_symbols_from_core {
    local checked=0
    local failed=0
    for framework in "$XCFRAMEWORK_PATH"/*.xcframework/*/*.framework; do
        local name
        name=$(basename "$framework" .framework)
        local binary="$framework/$name"
        [[ -f "$binary" ]] || continue
        for arch in $(lipo -archs "$binary"); do
            checked=$((checked + 1))
            if nm -m -arch "$arch" "$binary" | grep override_ | grep -q "from TealiumCore"; then
                echo "error: $binary ($arch) resolves override_ symbols from TealiumCore" >&2
                failed=1
            fi
        done
    done
    if [[ $checked -eq 0 ]]; then
        echo "error: no framework binaries found in $XCFRAMEWORK_PATH" >&2
        exit 1
    fi
    if [[ $failed -ne 0 ]]; then
        exit 1
    fi
    echo "Checked $checked binaries: none resolves override_ symbols from TealiumCore"
}

# do the work
surmagic xcf

verify_no_override_symbols_from_core

# Code Sign
for frameworkname in "$XCFRAMEWORK_PATH"/*.xcframework; do
    echo "Codesigning $frameworkname"
    codesign --timestamp -s "$CERTIFICATE" "$frameworkname" --verbose
    codesign -v "$frameworkname" --verbose
done

zip_xcframeworks

mv "${ZIP_PATH}" "../"

echo ""
echo "Done! Upload ${ZIP_PATH} to GitHub when you create the release."
