# Atmos

Live, customizable wallpaper for the macOS desktop **and lock screen**. Free, and distributed only through GitHub.

This is an early version with one scene (Ridgeline, mountains that follow the time of day) and one clock (Numeral), in solid color or Liquid Glass.

## Build and run

Requires macOS 26 or later, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/install.sh
```

This builds Atmos, installs it in `~/Applications` and registers its wallpaper with macOS. Then open Atmos and choose
it in System Settings > Wallpaper. The wallpaper keeps running after you quit the app.

Use the script rather than running a copy from a build folder. macOS remembers where the extension was launched from,
and deleting that copy makes it switch to a default wallpaper.

```sh
swift test --package-path Packages/AtmosKit                     # tests
swift run --package-path Packages/AtmosKit atmos-stills <dir>   # images for visual review
```

Extension log: `log stream --predicate 'subsystem == "io.github.noahahoward.atmos"'`

## Please note

Lock screen support relies on private macOS features, so a macOS update can break it.
See [architecture](docs/architecture.md) and [lock screen findings](docs/lock-screen-findings.md).
Parts of the extension are adapted from Phosphene; see [THIRD_PARTY.md](THIRD_PARTY.md).
