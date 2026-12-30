# Clock faces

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

Still to do as clocks: Solar Graph, Astronomy, Meridian, Wayfinder, Count Up, Playtime, Reflections.
Still to do, probably as animated backdrops: Flow, Flux, Kaleidoscope, Motion, Palette, Timelapse, Pride and Unity styles.

## Adding a face

Add a `DrawnFace` (or an `analog(...)` for one with hands) in `AtmosRendering/Faces` and list it in that file's `all`.
Each face has three layers: `under` (dial), `shapes` (what turns to glass) and `over` (second hand, small text).
`content` must name everything a layer shows, because a layer is redrawn only when its content changes. The tests check
this for every face, and that every option has a visible effect. Review the look with `atmos-stills <dir> faces`.
