# Lock screen spike

**Question:** can Atmos show live-rendered scenes, not just looped video, on the macOS lock screen?

Throwaway code. Atmos ships only as a GitHub download, never on the App Store, so private APIs are acceptable.

## Routes considered

| Route | Lock screen | Live rendering | Notes |
|---|---|---|---|
| `com.apple.wallpaper` extension (private WallpaperExtensionKit) | Yes, per Phosphene | Under test here | Also covers the desktop, Spaces and System Settings |
| Inject a video into Apple's Aerials folder | Reported by LivePaper | No, video only | Edits Apple's own files |
| SkyLight space at level 400 | Reported on macOS 26.6.2 | Yes | Draws *above* the lock screen UI, so suits widgets, not a background |
| Desktop-level `NSWindow` | No | Yes | Public API. Fallback if the extension breaks |

The extension point file names a `com.apple.private.wallpaper.extension` entitlement. Phosphene ships without
it, and so does Apple's own Aerials extension.

## Verified on macOS 27.3.1 (26C91), Apple M5 Max

- Metal through IOSurface sample buffers, `CAMetalLayer`, and Core Animation all composite when a remote
  `CAContext` is hosted by a second process. 242 frames in 8 s, and the clock hand tracked real time.
- The private reply classes load, and the System Settings payload decodes with our tile intact.
- The extension builds, sandboxed and ad hoc signed.

## Not verified yet

- That macOS launches this extension, with this signature.
- That WallpaperAgent composites all three layer types, on the desktop and on the lock screen.
- That frames keep advancing while locked. The extension logs frame counts with the lock state every 2 s.
- Display sleep, multiple displays, long-run stability, energy use.

## Running

`./build.sh <dir>` builds without installing. `Harness/main.swift` documents the cross-process test.
