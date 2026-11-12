#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Simulator builds do not need an Apple account. Device builds use the team
# selected in Xcode or supplied as DEVELOPMENT_TEAM on the command line.
platform="${1:-simulator}"
if [ "$#" -gt 0 ]; then shift; fi
configuration="${CONFIGURATION:-Debug}"
scheme="HOSBoard-iPad"
derived_data="build/iOS"
if [[ "$platform" == usb || "$platform" == usb-unsigned ]]; then
    scheme="HOSBoard-iPad-USB"
    derived_data="build/iOS-USB"
fi
args=(-project HOSBoard.xcodeproj -scheme "$scheme"
      -configuration "$configuration" -derivedDataPath "$derived_data")
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    args+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
fi
case "$platform" in
    simulator)
        xcodebuild "${args[@]}" -sdk iphonesimulator \
            -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO "$@" build
        ;;
    device)
        xcodebuild "${args[@]}" -sdk iphoneos \
            -destination 'generic/platform=iOS' -allowProvisioningUpdates "$@" build
        ;;
    usb)
        # Do not pass a global -sdk: the dependency uses the DriverKit SDK.
        # Requires a paid development team with DriverKit provisioning.
        xcodebuild "${args[@]}" -destination 'generic/platform=iOS' \
            -allowProvisioningUpdates "$@" build
        ;;
    usb-unsigned)
        # Compile/package validation only. This product cannot be installed.
        xcodebuild "${args[@]}" -destination 'generic/platform=iOS' \
            CODE_SIGNING_ALLOWED=NO "$@" build
        ;;
    *)
        echo "Usage: bash tools/build-ios.sh [simulator|device|usb|usb-unsigned] [xcodebuild settings...]" >&2
        exit 2
        ;;
esac
