<div align="center">

<img src="docs/icon.png" width="128" alt="">

# Owlshade

**Make your Mac's screen darker than its lowest setting, and still read everything.**

<a href="https://github.com/ankitkhare-joyent/owlshade/releases/latest/download/Owlshade.dmg"><img src="docs/download.svg" width="320" alt="Download for Mac"></a>

<br>

<img src="docs/demo.webp" width="800" alt="A bright web page is darkened with Owlshade's slider while its text stays readable, then warmed, drawn in chalk and scrolled">

<sub><a href="docs/demo.mp4?raw=true">Download as a video</a> to pause or watch it full screen</sub>

</div>

## Install

1. **Download** with the button above and open the file. Drag the owl onto **Applications**.
2. **Open Owlshade** from Applications. The first time, your Mac says it wasn't opened. Click **Done**.
3. Go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. Confirm with your password or Touch ID if asked. After that it opens normally.
4. The Owlshade panel opens. Click **Allow…** so it can brighten text, turn on Owlshade in the list, then click **Relaunch**.

Owlshade lives in the menu bar at the top of the screen: click the owl to change anything. Too dark? Press **Control + Option + Command + 0**.

<details>
<summary><b>Watch the installation</b> (30 seconds)</summary>
<br>

<img src="docs/install.webp" width="800" alt="The installation steps above, one after another">

<a href="docs/install.mp4?raw=true">Download as a video</a>. This is an illustration: the windows on your Mac may look a little different.

</details>

<details>
<summary>Why does my Mac show a warning?</summary>

Apple shows it for every app whose maker doesn't pay for a developer account. Owlshade is free and all of its code is on this page, so anyone can check it or build it themselves. If there is no Open Anyway button, try opening Owlshade once more and look again; on a work or school Mac, it may be blocked by your organisation.

To update, download it again, replace the old copy and click Open Anyway once more. Your settings stay. To remove it, quit it from its panel and drag it to the Trash.

</details>

## What it looks like

**The same page, equally dark.** An ordinary dimmer on the left, Owlshade on the right:

<img src="docs/compare.webp" alt="The same web page twice: with an ordinary dimmer its text is almost invisible, with Owlshade it is easy to read">

| Pictures brought back | Chalkboard |
| --- | --- |
| <img src="docs/pictures.webp" alt="A dark page with bright text and a softly lit photo of an owl"> | <img src="docs/chalkboard.webp" alt="The same page drawn in chalk on a blackboard"> |

**Everything is in one panel**, under the owl in the menu bar. Here, with the Reading preset:

<img src="docs/panel.webp" alt="Owlshade's panel, with sliders for darkness, warmth and screen brightness, presets, and switches for text, borders and pictures">

## What it does

Ordinary dimmers darken text and background together, so the lowest usable setting is wherever text stops being legible. Owlshade tells backgrounds, pictures and text apart and gives each its own brightness: at 100% darkness the screen is nearly black, and only what you choose to brighten stands out.

- **Shade:** covers every display, Space and full-screen app.
- **Brighten text:** light text stays bright. Dark text on a light page is redrawn as light text once the page is dark enough.
- **Borders and lines:** lights up dividers, title bars and panel edges, so windows keep their structure in the dark. Has its own switch.
- **Brighten pictures:** optionally keeps photos, thumbnails and icons lighter than the rest.
- **Screenshots:** leave the shade out, unless you turn on "Show the shade in screenshots".
- **Chalkboard:** a one-click preset that draws the whole screen in chalk on a blackboard. Your own settings return when you turn it off.
- **Codes still scan:** QR codes, barcodes and similar are shown evenly dimmed, never inverted or drawn in chalk.
- **Warmth:** tints the screen towards candlelight.
- **Screen brightness:** the display's real backlight, in the same panel. The shortcuts can lower it first and add shade after.
- **Presets:** save a look and return to it with one click. Reading and Night are included.
- **Apps:** use a preset, or no shade, while a chosen app is in front. Games can be left alone automatically.
- **Black out:** turns one screen fully black until you click it.
- **Face light:** rings the screen in warm white for video calls.
- **External monitors:** brightness, contrast and volume over DDC/CI, and brightness that follows the built-in display. See Limitations.
- **Per display:** set each display's darkness separately, or 0% to leave one alone.
- **Schedule and pause:** turn on and off at set times or from sunset to sunrise, or pause for five minutes.
- **Pointer:** optionally dim the mouse pointer along with everything else.
- **Shortcuts:** all can be changed, and F-keys work on their own.

## Build it yourself

Needs macOS 13 or later and the Command Line Tools (`xcode-select --install`). Xcode isn't required.

```bash
git clone https://github.com/ankitkhare-joyent/owlshade.git
```

```bash
cd owlshade
```

```bash
make install
```

```bash
open /Applications/Owlshade.app
```

Brightening text needs Screen Recording permission: allow Owlshade in System Settings > Privacy & Security, then relaunch it. Frames are processed on the GPU and never saved or sent anywhere. Without permission, Owlshade works as a plain shade.

The first build creates a self-signed certificate in its own keychain, `~/Library/Keychains/owlshade-signing.keychain-db`, and signs every build with it. That is why the permission survives rebuilds. The certificate isn't trusted for anything else. Because its password is in `scripts/`, software already running as you could use it to sign something as Owlshade; delete the keychain if you'd rather approve each build.

## Shortcuts

These are the defaults, all with Control + Option + Command. Change them under More options.

| Key | Action |
| --- | --- |
| Up / Down | Lighter / darker |
| Left / Right | Dimmer / brighter text |
| 0 | Shade on or off |
| T | Text boost on or off |
| B | Chalkboard on or off |
| P | Pause for five minutes, or resume |
| K | Black out the screen under the pointer |
| L | Face light on or off |

If the screen is ever too dark to use, press Control + Option + Command + 0, which also ends a blackout. The settings panel always opens above the shade.

## How it works

ScreenCaptureKit captures the screen without Owlshade's own windows, and Metal redraws it. Each frame is summarised in 16-pixel tiles. Tiles of one flat colour are joined up, and a large connected area is a background; anything smaller, such as an icon or a photo, is a picture. Within those, a finer grid marks solid spots, where a 32-pixel disc fits. Whatever is joined to a solid spot belongs to a picture or button; what isn't is text. Icons, such as those in the Dock and the app switcher, are found as whole square objects standing on calmer surroundings, and dimmed evenly. Borders are long straight edges between flat areas. No rule depends on a particular website or app.

QR codes are recognised by their corner marks in every frame. Other codes are found by Apple's detector shortly after the screen settles.

Everything on screen comes from the same captured frame, so text and page move together when scrolling. If capture stops, a plain shade takes over.

The shade lives in its own Space above all others, so it stays put in full-screen apps and while swiping between Spaces. This uses undocumented macOS calls, with a fallback if they ever disappear.

macOS ignores clicks on permission dialogs, and hides App Store install buttons, while another window covers them. When one of those is showing, or you're picking a window to screenshot, Owlshade removes its window and dims through the display's colour table instead. Text boost returns when you're done.

This finds shapes rather than reading words, because OCR is too slow to follow scrolling.

Sunset and sunrise are worked out from your time zone's main city, so no location permission is needed. The backlight is set through undocumented macOS calls, and monitors through DDC/CI commands on Apple silicon.

## Limitations

- Monitor control (DDC/CI) has only been tested against the protocol, not on a real monitor. It needs Apple silicon, and many docks and HDMI ports don't pass the commands on. Monitors without it are still shaded.
- A game is recognised by the category its maker gave it.
- What you see is about a frame behind the real screen while text boost is on.
- Over photos, only crisp white text is brightened; other text is dimmed like the photo.
- Barcodes other than QR codes take about half a second to be recognised, or up to two seconds while something on screen keeps moving.
- macOS shows its screen recording indicator while text boost is on, and may ask you to renew permission from time to time.
- Protected video can't be captured, so it is only shaded.

## Test

```bash
make test
```

This runs the real shader on imitation screens in memory: a video site in dark and light mode, a desktop, an article and a three-panel app. It also reads QR codes, barcodes, Aztec and PDF417 codes back from the result.

```bash
make ui-test
```

This also runs the real app off-screen, clicking its real controls and scrolling at 60 frames a second. Nothing appears on your display. It measures frame rate, delay and processor load too. It doesn't cover screen capture, full-screen apps or switching Spaces, which need a real screen.

`scripts/release.sh` builds `dist/Owlshade.dmg`, the file behind the download button.

`scripts/demo.sh` makes the pictures and videos on this page. It runs a web page through the real shader, with the real panel on top, on a made-up desktop that is never shown on a screen.

To redraw the app icon after changing `scripts/icon.swift`, run `scripts/icon.sh`.

```bash
make real-sites
```

This loads the most visited websites in a separate headless Chrome, shades them and lists the ones worth a look.

To try the shader on a screenshot, with darkness and text brightness from 0 to 1:

```bash
dist/Owlshade.app/Contents/MacOS/Owlshade --render in.png out.png 1 0.6
```

## Credits

Several features were inspired by other apps. No code was copied from them.

- [Lunar](https://lunar.fyi/): backlight and shade on one scale, app presets, blackout and face light.
- [MonitorControl](https://github.com/MonitorControl/MonitorControl): monitor brightness, contrast and volume, and displays that follow the built-in one.
- [Dimly](https://github.com/Punshnut/macos-dimly): saved profiles, warmth and the sunset schedule.
- [QuickShade](https://apps.apple.com/us/app/quickshade/id931571202?mt=12): the original idea of a shade below minimum brightness.

The pictures and videos on this page show Wikipedia's [Tawny owl](https://en.wikipedia.org/wiki/Tawny_owl) article, by [its editors](https://en.wikipedia.org/w/index.php?title=Tawny_owl&action=history), shaded by Owlshade. The photos in it are by [Martin Mecnarowski](https://commons.wikimedia.org/wiki/File:Strix_aluco_3_(Martin_Mecnarowski).jpg) ([CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/)) and [Catalaalatac](https://commons.wikimedia.org/wiki/File:Poll_de_gamar%C3%BAs_eurasi%C3%A0tic_(Strix_aluco).jpg) (CC BY-SA 4.0), and the map is by [Achim Raschka](https://commons.wikimedia.org/wiki/File:Strix_aluco_distribution_map.png) (CC BY-SA 3.0). These pictures and videos are shared under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), not MIT.

## Licence

[MIT](LICENSE)
