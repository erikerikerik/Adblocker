#!/bin/bash
# Checks local prerequisites for building the StreamGuard Network Extension.

set -e

echo "StreamGuard System Extension prerequisites"
echo ""

if xcodebuild -version >/tmp/streamguard-xcode-version 2>/tmp/streamguard-xcode-error; then
    cat /tmp/streamguard-xcode-version
else
    echo "Xcode: NOT READY"
    cat /tmp/streamguard-xcode-error
    echo ""
    echo "Install full Xcode from the App Store, then run:"
    echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    exit 1
fi

echo ""
echo "Code signing identities:"
security find-identity -p codesigning -v || true

echo ""
echo "Required Apple Developer capabilities:"
echo "  - System Extension"
echo "  - Network Extension: Content Filter Provider"
echo "  - App Group: group.com.streamguard"
echo ""
echo "Local files:"
for path in \
    "SystemExtension/StreamGuardApp.entitlements" \
    "SystemExtension/StreamGuardFilter/StreamGuardFilter.entitlements" \
    "SystemExtension/StreamGuardFilter/Info.plist" \
    "SystemExtension/StreamGuardFilter/FilterDataProvider.swift"
do
    if [[ -f "$path" ]]; then
        echo "  OK  $path"
    else
        echo "  MISSING  $path"
    fi
done
