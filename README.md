# Atmos

Live, customizable wallpaper for the macOS desktop **and lock screen**. Free, and distributed only through GitHub.

## Install

Requires a Mac with Apple silicon (not Intel) and macOS 26 or later. Paste this into Terminal:

```sh
curl -fL https://github.com/noahahoward/atmos/releases/latest/download/Atmos.zip -o /tmp/Atmos.zip \
  && mkdir -p ~/Applications \
  && rm -rf ~/Applications/Atmos.app \
  && ditto -x -k /tmp/Atmos.zip ~/Applications \
  && rm /tmp/Atmos.zip \
  && open ~/Applications/Atmos.app
```

Then choose **Atmos** in System Settings > Wallpaper. It keeps running after you quit the app.

To update, quit Atmos and paste the same command again. Your settings are kept.

### If macOS blocks Atmos

Atmos is free and isn't registered with Apple's paid developer program, so macOS may say it can't verify the app,
especially if you downloaded it with a browser. To allow it:

1. Try to open Atmos. When the warning appears, click **Done**, not **Move to Trash**.
2. Open **System Settings** and click **Privacy & Security** in the sidebar.
3. Scroll down to **Security**. Next to the message about Atmos, click **Open Anyway**.
   The button is only there for about an hour after you try to open the app.
4. Enter your Mac password, then confirm that you want to open it.

You only need to do this once per download. Only do it for a copy from this page.
Apple explains the setting [here](https://support.apple.com/guide/mac-help/mh40616/mac).

### Hide the macOS lock screen clock

macOS draws its own clock over the wallpaper. To see only the Atmos one, open Atmos, choose
**Lock Screen** at the top of the controls, and turn on **Hide macOS clock**.
This changes a macOS setting, so turn it off again before you remove Atmos.

### Give the lock screen its own look

Choose **Lock Screen** at the top of the controls and turn on **Different from desktop**. For a clock on the lock screen
only, then choose **Desktop** and turn off **Show clock**. The screen saver uses the lock screen's look.

### Use your own photo, video or web page

Choose the scene **Photo, Video or Web**, then choose or drop a file, or paste a link:

- Photos, GIFs, and videos in formats macOS can play, such as MP4 and MOV
- HTML pages: a single file, or a folder with an `index.html`
- Wallpaper Engine's **web** and **video** wallpapers (choose the wallpaper's folder). Its "scene" wallpapers can't be used
- Any web page or YouTube video that allows it. YouTube plays in its own player, so it needs internet and may show ads. A small YouTube icon marks
  these videos

All of them work with the clock, widgets and effects, also on the lock screen, and always without sound. Atmos keeps a copy of your
files in `~/Library/Application Support/Atmos/Media`.

### Add effects

Under **Effects**, switch on any mix of parallax, fog, rain, lightning, snow, embers, raindrops on glass, color, vignette and
film grain. They work over every scene, behind the clock. If **Reduce Motion** is on in macOS, parallax is off and lightning
flashes once instead of twice.

### Add widgets

Under **Widgets**, choose **Add Widget**, then drag it into place in the preview. The desktop and lock
screen can each have their own.

With the **Grid** clock, drop a widget onto one of the small panels to replace it. You can also switch those panels off.

Weather and Forecast get their data from [Open-Meteo](https://open-meteo.com). Atmos goes online only for these, and sends
only the city you search for and choose. The other widgets work offline.

Calendar needs your permission in macOS. Your events stay on your Mac, and while it is locked the widget shows only "Busy"
and the time, unless you choose to show names. macOS may ask for permission again after you update Atmos.

### Save looks and change them by the time of day

Under **Saved Looks**, keep the current scene, clock, widgets and effects under a name. **Change by time of day** then shows them from
sunrise, sunset or any time, even while Atmos is closed. **Export** makes a file for sharing. It leaves out your photos, videos, pages,
web addresses other than YouTube videos, weather cities and countdown names and dates.

### If the menu bar is hard to read

macOS makes menu bar text black or white to suit the wallpaper behind it. To choose for yourself, for example because
another app covers that strip, set **Menu bar text** to White or Black in Atmos. It tints the strip
behind the menu bar while windows fill the screen or another app covers it, and leaves the empty desktop alone.

## About

This is an early version with 9 animated scenes, your own photos, videos and web pages, 20 [clock faces](docs/clock-faces.md),
7 widgets and 10 effects.

## Build from source

Requires macOS 26 or later, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
scripts/install.sh
```

This builds Atmos, installs it in `~/Applications` and registers its wallpaper with macOS. Then open Atmos and choose
it in System Settings > Wallpaper.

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

## License

[MIT](LICENSE). Atmos is an independent project, not connected with Apple, YouTube or Wallpaper Engine.
