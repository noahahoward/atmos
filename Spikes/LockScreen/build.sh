#!/bin/bash
# Builds the spike into a folder. Does not install or register anything.
# usage: build.sh <output dir>   (SIGN_IDENTITY defaults to ad hoc)
set -euo pipefail
cd "$(dirname "$0")"
out="${1:?output dir}"; app="$out/Atmos Spike.app"; appex="$app/Contents/Extensions/AtmosSpikeExtension.appex"
id=io.github.noahahoward.atmos.spike
rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$appex/Contents/MacOS"
plist() { # path, bundle id, executable, package type
  plutil -create xml1 "$1"
  plutil -insert CFBundleIdentifier -string "$2" "$1"; plutil -insert CFBundleExecutable -string "$3" "$1"
  plutil -insert CFBundleName -string "$3" "$1"; plutil -insert CFBundleDisplayName -string "Atmos Spike" "$1"
  plutil -insert CFBundlePackageType -string "$4" "$1"; plutil -insert CFBundleShortVersionString -string 0.1 "$1"
  plutil -insert CFBundleVersion -string 1 "$1"; plutil -insert LSMinimumSystemVersion -string 26.0 "$1"
  plutil -insert CFBundleInfoDictionaryVersion -string 6.0 "$1"
  # LaunchServices needs the platform to record the embedded extension.
  plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$1"; plutil -insert DTPlatformName -string macosx "$1"
}
plist "$app/Contents/Info.plist" "$id" AtmosSpike APPL
plutil -insert LSUIElement -bool true "$app/Contents/Info.plist"
plist "$appex/Contents/Info.plist" "$id.extension" AtmosSpikeExtension 'XPC!'
plutil -insert EXAppExtensionAttributes -json '{"EXExtensionPointIdentifier":"com.apple.wallpaper"}' "$appex/Contents/Info.plist"
target=arm64-apple-macosx26.0
swiftc -swift-version 5 -O -target $target App/main.swift -o "$app/Contents/MacOS/AtmosSpike" &
swiftc -swift-version 5 -O -target $target -module-name AtmosSpikeExtension -import-objc-header Extension/Bridging.h \
  -application-extension -Xlinker -e -Xlinker _NSExtensionMain Extension/*.swift -o "$appex/Contents/MacOS/AtmosSpikeExtension" & ext=$!
wait $ext; wait
codesign -f -s "${SIGN_IDENTITY:--}" -o runtime --entitlements Extension/Sandbox.entitlements "$appex"
codesign -f -s "${SIGN_IDENTITY:--}" -o runtime "$app"
codesign --verify --deep --strict "$app" && echo "built $app"
