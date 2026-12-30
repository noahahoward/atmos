# Clock faces and scenes

Faces are original designs covering the kinds of watch face people know, under our own names. Do not copy Apple's
artwork or names, and do not make faces based on other companies' brands or characters (Nike, Hermès, Snoopy).

| Atmos face | Covers |
|---|---|
| Numeral | Large digital time |
| Minimal | Simple |
| Field | Utility |
| Pacific | California |
| Metro | Metropolitan |
| Quarter | Typograph |
| Dual Time | GMT |
| Chronometer | Chronograph Pro, Infograph (no stopwatch) |
| World | World Time |
| Regulator | Exactograph |
| Stack | X-Large, Numerals Duo, Contour (outline style) |
| Grid | Modular, Modular Duo, Modular Ultra |
| Rings | Activity Analog (time progress; Macs have no activity data) |
| Solar | Solar Dial, Solar Analog |
| Moon | Lunar |
| Horizon | Solar Graph |
| Quartet | Meridian |
| Expedition | Wayfinder (no compass or dive data) |
| Countdown | Count Up (to or since a date, as a wallpaper has no start button) |
| Toybox | Playtime |

Some watch faces are mostly moving pictures, so they are backdrops that work with any clock:

| Atmos scene | Covers |
|---|---|
| Ridgeline | Timelapse (a landscape that follows the time of day) |
| Planet | Astronomy |
| Silk | Flow |
| Tide | Flux |
| Glow | Palette, Unity styles |
| Threads | Pride styles, with the Spectrum palette |
| Prism | Kaleidoscope |
| Orbs | Motion |
| Sunray | Reflections |

## Adding a face

Add a `DrawnFace` (or an `analog(...)` for one with hands) in `AtmosRendering/Faces` and list it in that file's `all`.
Each face has three layers: `under` (dial), `shapes` (what turns to glass) and `over` (second hand, small text).
`content` must name everything a layer shows, because a layer is redrawn only when its content changes. The tests check
this for every face, and that every option has a visible effect. Review the look with `atmos-stills <dir> faces`.

A face can list `slots`: panels that a toggle switches off, leaving room for a widget. `WidgetLayout` finds them, and a widget
in a slot fills it exactly and follows the clock. Grid is the example.

## Adding an effect

Add an `Effect` in `Effects/Effects.swift` and list it in `all`, which is also the drawing order. Its shader pieces are a `color`
that changes a pixel and, if needed, a `bend` that looks elsewhere in the scene. Review with `atmos-stills <dir> effects`.

## Adding a widget

Add a `Widget` in `Widgets/Widgets.swift` and list it in `all`. The panel, its material and its size come for free.
`content` must name everything that is drawn. Review the look with `atmos-stills <dir> widgets`.

## Adding a scene

Add a `ShaderDefinition` in `Scenes/ShaderScenes.swift` and list it in `SceneCatalog`. Palette, motion and night
dimming come with it. Scenes loop every 6,400 seconds, and the tests fail if the loop has a visible seam.
