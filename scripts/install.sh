#!/bin/bash
# Builds Atmos and installs or updates it in ~/Applications, leaving no build files behind.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$HOME/Applications/Atmos.app"
appex="Contents/Extensions/AtmosWallpaper.appex"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
build="$(mktemp -d)"
built="$build/Build/Products/Release/Atmos.app"
cleanup() {
  # xcodebuild registers its own copy. Forget it before deleting, or macOS may keep launching the deleted path.
  pluginkit -r "$built/$appex" 2>/dev/null || true
  "$lsregister" -u "$built" 2>/dev/null || true
  rm -rf "$build"
}
trap cleanup EXIT

xcodegen generate --quiet
if ! xcodebuild -project Atmos.xcodeproj -scheme Atmos -configuration Release -derivedDataPath "$build" \
    -destination 'platform=macOS' build > "$build/log" 2>&1; then
  grep -E 'error:' "$build/log" | sort -u; exit 1
fi
mkdir -p "$HOME/Applications"
staged="$HOME/Applications/.Atmos-installing.app"
rm -rf "$staged"; ditto "$built" "$staged"
rm -rf "$app"; mv "$staged" "$app"
cleanup
"$lsregister" -f "$app"
pluginkit -a "$app/$appex"
# If Atmos is the current wallpaper, macOS only picks up the new copy after its wallpaper process restarts.
if pkill -f "$app/$appex"; then killall WallpaperAgent 2>/dev/null || true; fi
echo "Installed $app"
