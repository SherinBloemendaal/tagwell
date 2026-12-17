#!/usr/bin/env bash
# Builds Tagwell.app into ./build, ad-hoc signed so it runs without a developer certificate.
#
#   VERSION=1.2.0       sets the version shown in Finder and About (default: the one in Resources/Info.plist)
#   UNIVERSAL=1         builds for Apple Silicon and Intel in one app (used for releases)
#   SIGN_IDENTITY=...   signs with that identity from the keychain, for example
#                       "Developer ID Application: Name (TEAMID)", with the hardened runtime and a
#                       timestamp, so Apple can notarize the app (default: "-", an ad-hoc signature)
set -euo pipefail

cd "$(dirname "$0")"

arch_flags=()
if [ "${UNIVERSAL:-0}" = "1" ]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

swift build -c release --product Tagwell ${arch_flags[@]+"${arch_flags[@]}"}
binary="$(swift build -c release --product Tagwell ${arch_flags[@]+"${arch_flags[@]}"} --show-bin-path)/Tagwell"

app="build/Tagwell.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$binary" "$app/Contents/MacOS/Tagwell"
# macOS decides how to draw an app from the SDK version recorded in its binary: an app "built with"
# an older SDK gets that system's look. The Swift Build engine (SwiftPM's default from Swift 6.4)
# records the deployment target there instead of the SDK it used, so the real SDK version is
# written back. Done before signing, since it changes the binary.
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
min_version="$(vtool -show-build "$app/Contents/MacOS/Tagwell" | awk '$1 == "minos" { print $2; exit }')"
recorded_sdk="$(vtool -show-build "$app/Contents/MacOS/Tagwell" | awk '$1 == "sdk" { print $2; exit }')"
[ -n "$min_version" ] && [ -n "$recorded_sdk" ] || { echo "build-app: cannot read the build version of the binary" >&2; exit 1; }
if [ "$recorded_sdk" != "$sdk_version" ]; then
    vtool -set-build-version macos "$min_version" "$sdk_version" -replace \
        -output "$app/Contents/MacOS/Tagwell" "$app/Contents/MacOS/Tagwell" 2>/dev/null
fi
still_wrong="$(vtool -show-build "$app/Contents/MacOS/Tagwell" | awk -v sdk="$sdk_version" '$1 == "sdk" && $2 != sdk')"
[ -z "$still_wrong" ] || { echo "build-app: the binary does not record SDK $sdk_version" >&2; exit 1; }
# Sparkle, for in-app updates. ditto keeps the framework's symlinks and its own signature.
ditto "$(dirname "$binary")/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

if [ -n "${VERSION:-}" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$VERSION" "$app/Contents/Info.plist"
fi

identity="${SIGN_IDENTITY:--}"
if [ "$identity" = "-" ]; then
    codesign --force --sign - "$app"
else
    sign() { codesign --force --timestamp --options runtime --sign "$identity" "$@"; }
    # Sparkle ships ad-hoc signed and Apple notarizes only code signed by the app's own team, so its
    # helpers are signed first, from the inside out, then the framework and the app around them.
    sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
    [ -d "$sparkle" ] || { echo "build-app: Sparkle.framework has no Versions/B; check the signing paths" >&2; exit 1; }
    sign "$sparkle/XPCServices/Installer.xpc"
    # The downloader keeps the entitlements Sparkle gave it.
    sign --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
    sign "$sparkle/Autoupdate"
    sign "$sparkle/Updater.app"
    sign "$app/Contents/Frameworks/Sparkle.framework"
    sign "$app"
fi
codesign --verify --deep --strict "$app"
echo "Built $app"
