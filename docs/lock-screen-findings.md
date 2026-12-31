# Lock screen findings

**Question:** can Atmos show live-rendered scenes, not just looped video, on the macOS lock screen?

These results come from a throwaway test on the `spike/lock-screen` branch. Atmos ships only as a GitHub download, never on the App Store, so private APIs are acceptable.

## Routes considered

| Route | Lock screen | Live rendering | Notes |
|---|---|---|---|
| `com.apple.wallpaper` extension (private WallpaperExtensionKit) | **Yes, verified** | **Yes, verified** | Also covers the desktop, Spaces and System Settings |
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

- macOS launches the extension with an ad hoc signature and no private entitlement.
- **Lock screen: works.** On the built-in display the scene stayed visible throughout a 54 s lock, confirmed by eye.
  The extension logged 1,560 frames in 52 s while locked (30.0 fps), the same rate as unlocked.
- macOS sends `mode=locked` and `mode=default` updates, so scenes can react to locking.
- Restoring the saved wallpaper store and restarting WallpaperAgent brought the old wallpaper back exactly.

## Build requirements found the hard way

- Link with `-e _NSExtensionMain`. A plain `main` traps inside ExtensionFoundation at launch.
- Registering the app did not register the embedded extension here. `pluginkit -a <appex>` did.
- The extension's container is protected, so the app cannot assume it can read or delete it. Use the unified log.

## macOS ends the extension when it re-registers the app

This happens on install and on the first launch after an update. `pkd` asks `launchd` to remove every instance of the
extension, and WallpaperAgent does not acquire the wallpaper again: later updates fail with NSCocoaErrorDomain 4099.
The desktop keeps the last frame, so nothing looks wrong until the lock screen turns black. Opening Wallpaper settings
restarts the extension but only for its preview. Restarting WallpaperAgent brings the wallpaper back.

`scripts/install.sh` does that after installing. The app also checks when it opens or comes to the front
(`WallpaperLiveness`), and restarts WallpaperAgent if nothing is drawing. Nothing repairs it while the app is closed.

## The macOS lock screen clock

The lock screen decides with `LUIUsesLargeDateAndTime` in LoginUIKit, which reads the boolean `UsesLargeDateTime` from
`com.apple.loginwindow` and shows the clock when it is missing. LoginUIKit also observes the key. The normal preference
search order applies, so a value in the user's own domain wins and needs no password. `SystemClock` writes it there.
The login window after a restart runs before any user is logged in, so it may still show the clock.

## Web pages in the extension

`WKWebView` works in the sandboxed wallpaper extension with only the network client entitlement, in a borderless window placed beyond
the displays. WebKit stops pages it believes are out of sight; the private `_setWindowOcclusionDetectionEnabled:` prevents that.
`takeSnapshot` without waiting for screen updates returns a full-size picture in about 20 ms, and two requests at a time reach 60 a second
at two thirds of the size.

A web view can also be shown live. Hosting its window's context with `CALayerHost` inside the wallpaper's layer tree works on the
desktop, as does moving the view's layer there. `CAPortalLayer` showed nothing.

About a second after a reinstall, `pkd` tidies up the old copy and often unregisters the new one with it. macOS then falls back to
one of its own wallpapers while still naming Atmos as the choice. `scripts/install.sh` waits until the registration has stayed for
three seconds, and the app checks a few times when it opens.

## Not verified yet

- Display sleep and wake, multiple displays, Spaces, fast user switching, and the login window after a restart.
- Long-run stability, and behaviour of a downloaded (quarantined or notarized) copy.
- Energy use. The extension used about 5.5% CPU and 33 MB while drawing two full-size surfaces, because System
  Settings kept a preview alive. WindowServer read 47% in one sample with no baseline taken, so that needs measuring.
  The spike ignores `activity` and idle previews; the real app must slow down or stop for them.
