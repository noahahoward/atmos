# Architecture

```
Atmos.app ──writes──▶ ~/Library/Application Support/Atmos/settings.json
    │                                   │ reads (read-only sandbox exception)
    └──── Darwin notification ────▶ AtmosWallpaper.appex ◀──XPC── WallpaperAgent (macOS)
                                        │
                                        └─ WallpaperSurface ─▶ desktop, lock screen, screen saver, previews
```

| Part | Job |
|---|---|
| `Packages/AtmosKit/AtmosCore` | Settings, scene options, playback policy, daylight. No UI or graphics. |
| `Packages/AtmosKit/AtmosRendering` | Scenes, clock faces, and `WallpaperSurface`, which animates a composition in a layer. |
| `WallpaperExtension` | Talks to WallpaperAgent. The only code that uses private macOS features. |
| `App` | Customization window. Its preview is a `WallpaperSurface`, the same renderer as the wallpaper. |

## Decisions

- **The wallpaper extension draws everything.** It is the only route found that covers the lock screen.
- **Scenes describe their own options.** A `SceneDescriptor` drives both validation and the controls in the app,
  so adding a scene means adding one renderer and listing it in `SceneCatalog`.
- **Backdrop and clock are drawn into one frame**, then sent as an IOSurface sample buffer. Snapshots macOS takes
  therefore include the clock.
- **Glass is drawn by `GlassMaterial`, not by macOS.** The system effect needs an app window. Ours copies the finished
  backdrop, then bends, blurs and lights it through any shape's outline. A clock face opts in by adding
  `GlassMaterial.options` and drawing its `shapes` and `details` separately; small text stays flat so it is readable.
  The editor is an ordinary window, so its panels use the real system glass.
- **Options can depend on other options** (`shownWhen`), so controls that would do nothing stay hidden.
- **Clock faces are drawn in three layers**, each cached until it changes, so a ticking second hand never redraws the
  dial, and glass hands bend the dial beneath them. See [clock faces](clock-faces.md).
- **Settings use a plain file**, because App Groups are a poor fit for ad hoc signing. A malformed file is kept
  aside, and a file from a newer version is never overwritten.
- **Shaders compile from source at launch**, so building does not need Xcode's separate Metal toolchain.
- **Playback rules are one pure value type**, `PlaybackState`: the display's own refresh rate or the user's limit, at most
  30 fps in Low Power Mode or when hot, 15 for System Settings previews, 1 while windows cover at least 90% of the
  desktop, and nothing while the display sleeps. The extension checks window frames twice a second, because macOS does not
  report coverage. It cannot tell that a window's contents are see-through, so the scene also slows behind a full-size
  translucent window.
- **Frames follow the display's refresh** through `CVDisplayLink`, which works without a window. `FrameDriver` falls back to
  a timer if that signal stops, because a stalled signal would freeze the lock screen.
- **Up to two frames are drawn at once.** Waiting for each to finish cut a 120 Hz lock screen to 95 fps while macOS was
  also using the GPU.
- **The next second's clock is drawn ahead of time**, off the frame's own queue, because building glass digits can take
  longer than a 120 Hz frame.
- **A `Look` holds the desktop's composition and, optionally, the lock screen's.** Both stay loaded and cross-fade when
  macOS reports a mode change. The screen saver uses the lock screen's, since it leads there.
- **Menu bar text has no setting in macOS**, which judges the live picture behind the bar and ignores windows over it. Atmos
  tints that strip instead (`MenuBarText`), in a deeper shade of the scene's own color and exactly as tall as the menu bar. Only while windows
  fill the display or something hides the strip; on an empty desktop the tint would show and macOS chooses well by itself.
  Behind another app's cover the strip is solid black or white, because it slides over that cover when desktops change. Measured on macOS 27.3.1: the text changed within two seconds.
- **Web pages run in a hidden web view inside the wallpaper process**, and Atmos draws pictures of them (`WebSource`). That makes a page
  a scene like any other, with effects and glass, also while locked. Measured in the extension at 2740x1772: 60 pictures a second for a
  canvas page, about 40 for YouTube. Pages get no camera, microphone, downloads, pop-ups or saved cookies, and an imported page can
  read only its own folder.
- **YouTube shows in its own player** (`LivePlayer`). The player's window, placed beyond the displays, is hosted as a layer in the
  wallpaper with `CALayerHost`, and Atmos draws a clear layer above it with the clock and the YouTube icon. The window ignores the
  mouse and never becomes key, the page swallows keys, the sound is off, and a pause that Atmos did not ask for is undone.
  - One player serves every surface with the same clip (`PlayerStage`), so all desktops and the lock screen show the same moment.
  - It keeps playing behind windows, unlike scenes. Resuming takes seconds and brings YouTube's buttons back, which Mission Control
    and the lock screen would show. It rests while the display sleeps, and behind windows in Low Power Mode or when the Mac is hot.
  - YouTube shows a title and buttons whenever playback starts. A cover hides them for 10 seconds at first, and a still of the last
    picture for 5 seconds after a rest or when the clip starts over. The cover never lasts beyond 25 seconds without a picture, so
    that a notice from YouTube can be read. This and the clock go against YouTube's rules on overlays; the owner chose both knowingly.
  - macOS registers an app without a Developer ID signature again at every launch, which ends the wallpaper's process. So the position
    is kept (`PlayerMemory`), and the video goes on from there.
- **There are no widgets.** macOS has its own. Atmos had some up to version 0.4.0; settings with them still load.
- **Videos are laid end to end for hours** in a composition, because seeking back to the start shows a gap.
- **Videos and pages rest** within two seconds of windows covering the desktop.
- **Effects share one shader** (`EffectLayer`), drawn in up to three stages: the air, water on the glass, and the whole picture. Each `Effect` supplies a piece of it, and one that is off costs a
  comparison, so nothing compiles while choosing. The scene is first drawn into a texture that effects can bend and blur.
  At 4112x2658 on an M5 Max an effect adds about 0.2 to 1.4 ms; all of them with a glass clock take 7.2 ms per frame.
- **Raindrops on glass are simulated, not drawn from a pattern** (`WaterSimulation`). Drops cling until their weight beats the grip of
  the glass, which varies from place to place, and they merge, follow wet paths and leave beads. A running drop has a front that
  leads and a tail that holds on and then snaps after it, trembles as its speed changes, and catches on the glass, so its shape never settles. `WaterLayer` adds up a smooth hill for
  every drop, so touching drops flow together, and bends light at the surface by Snell's law, into the water and out through the
  glass. Falling rain and lightning are drawn first, so they show through the drops. A pre-rendered film was considered: an hour at
  4112x2658 would take tens of gigabytes and could not bend a live scene. The simulation takes about 0.05 ms per frame.
- **Parallax is part of the scenes, not a sliding picture.** Scenes get `look`, how far the view has moved, and move near things
  more than far ones. The clock stays still in the editor.
- **Lightning stays far below three flashes a second**, the limit for photosensitive epilepsy, and a test checks it.
- **The schedule is worked out from the clock, never stored as a state**, by both the wallpaper and the editor. While it is on, the
  saved look it shows takes the place of the shared look, so editing changes that saved look.
- **Shared look files hold nothing personal** (`LookFile`): no media, web addresses other than a bare YouTube video, or countdown
  names and dates.
- **Settings only ever gain optional keys**, so files from older versions keep loading.

## Known limitations

- Sunrise and sunset are for the time zone's main city, from macOS's own time zone list, so that Atmos need not ask for a
  location. They can be off by half an hour, or more in very wide time zones.
- `CVDisplayLink` is deprecated, but its replacements need a window or screen object. Energy use at full rate is not measured.
- The compiler gives two actor-isolation warnings for `AVSampleBufferDisplayLayer`, which is used off the main thread.
- No HTML scenes, community scenes, or desktop-window fallback yet.
