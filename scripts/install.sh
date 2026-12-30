#!/bin/bash
# Builds Atmos and installs or updates it in ~/Applications, leaving no build files behind.
# With --package <file.zip>, makes the release download instead of installing.
set -euo pipefail
package=""
if [ "${1:-}" = "--package" ]; then package="$(cd "$(dirname "${2:?file name}")" && pwd)/$(basename "$2")"; fi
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
if [ -n "$package" ]; then
  codesign --verify --deep --strict "$built"
  ditto -c -k --keepParent "$built" "$package"
  echo "Packaged $package"; exit 0
fi
mkdir -p "$HOME/Applications"
staged="$HOME/Applications/.Atmos-installing.app"
rm -rf "$staged"; ditto "$built" "$staged"
rm -rf "$app"; mv "$staged" "$app"
cleanup
# Any other registered copy, such as one built in Xcode, could be launched instead of this one.
pluginkit -m -A -D -v -i io.github.noahahoward.atmos.wallpaper | awk -F '\t' '{print $NF}' | while read -r other; do
  [ "$other" = "$app/$appex" ] && continue
  case "$other" in /*AtmosWallpaper.appex) echo "Unregistering $other"; pluginkit -r "$other" || true; "$lsregister" -u "${other%/Contents/Extensions/*}" || true ;; esac
done
"$lsregister" -f "$app"
pluginkit -a "$app/$appex"
# Replacing the app stops its extension. If Atmos is the current wallpaper, macOS leaves the last frame frozen
# until its wallpaper process restarts.
store="$HOME/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
if plutil -p "$store" 2>/dev/null | /usr/bin/grep -c 'io.github.noahahoward.atmos.wallpaper' >/dev/null; then
  killall WallpaperAgent 2>/dev/null || true
  for _ in {1..20}; do pgrep -qf "$app/$appex" && break; sleep 0.5; done
  pgrep -qf "$app/$appex" || { echo "Installed, but the wallpaper did not restart. Choose Atmos again in Wallpaper settings."; exit 1; }
fi
echo "Installed $app"
