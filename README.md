# Atmos

Live, customizable wallpaper for the macOS desktop **and lock screen**. Free, and distributed only through GitHub.

This is an early version with one scene (Ridgeline, mountains that follow the time of day) and one clock (Numeral).

## Build and run

Requires macOS 26 or later, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
xcodebuild -project Atmos.xcodeproj -scheme Atmos -configuration Release -derivedDataPath build build
```

Move `build/Build/Products/Release/Atmos.app` to an Applications folder, open it, then choose **Atmos** in
System Settings > Wallpaper. The wallpaper keeps running after you quit the app.

`xcodebuild` also registers the copy in `build`. Before deleting that folder, run
`pluginkit -r <path to AtmosWallpaper.appex>`, or macOS may keep trying to launch the deleted copy.

```sh
swift test --package-path Packages/AtmosKit                     # tests
swift run --package-path Packages/AtmosKit atmos-stills <dir>   # images for visual review
```

Extension log: `log stream --predicate 'subsystem == "io.github.noahahoward.atmos"'`

## Please note

Lock screen support relies on private macOS features, so a macOS update can break it.
See [architecture](docs/architecture.md) and [lock screen findings](docs/lock-screen-findings.md).
Parts of the extension are adapted from Phosphene; see [THIRD_PARTY.md](THIRD_PARTY.md).
