# Inkglow

A macOS menu bar app that dims the screen below its minimum brightness and keeps text readable while it does.

Ordinary dimmers darken text and background together, so the lowest usable setting is wherever text stops being legible. Inkglow finds the text and lights only that, so the rest of the screen can go all the way to black.

- **Shade:** a click-through black overlay on every display, Space and full-screen app.
- **Brighten text:** light text shows through the shade. Dark text on a light page is redrawn as light text once the page is dark enough.
- **Contrast:** gives dim grey text an extra lift.
- **Per display:** set each display's darkness separately, or 0% to leave one alone.
- **Schedule and pause:** turn on and off at set times, or pause for five minutes.
- **Pointer:** optionally dim the mouse pointer along with everything else.
- **Shortcuts:** all can be changed, and F-keys work on their own.

## Build

Needs macOS 13 or later and the Command Line Tools (`xcode-select --install`). Xcode isn't required.

```bash
make install
```

```bash
open /Applications/Inkglow.app
```

Text boost needs Screen Recording permission: allow Inkglow in System Settings > Privacy & Security, then relaunch it. Frames are processed on the GPU and never saved or sent anywhere. Without permission, Inkglow works as a plain shade.

Local builds are signed ad hoc, so each rebuild needs the permission again. If the switch is already on but text boost says it needs permission, run `tccutil reset ScreenCapture app.inkglow.Inkglow` and relaunch. `make install SIGN="<your signing identity>"` avoids that.

## Shortcuts

These are the defaults, all with Control + Option + Command. Change them under More options.

| Key | Action |
| --- | --- |
| Up / Down | Lighter / darker |
| Left / Right | Dimmer / brighter text |
| 0 | Shade on or off |
| T | Text boost on or off |
| P | Pause for five minutes, or resume |

If the screen is ever too dark to use, press Control + Option + Command + 0. The settings panel always opens above the shade.

## How it works

ScreenCaptureKit captures the screen without Inkglow's own windows. A Metal shader estimates the background colour around each 16-pixel tile, then marks pixels that stand out from it and have background on two opposite sides: thin strokes. The overlay is transparent, so the real screen stays visible underneath with no added delay. If capture stops, the plain shade takes over.

The shade lives in its own Space above all others, so it stays put in full-screen apps and while swiping between Spaces. This uses undocumented macOS calls, with a fallback if they ever disappear.

macOS ignores clicks on permission dialogs, and hides App Store install buttons, while another window covers them. When one of those is showing, or you're picking a window to screenshot, Inkglow removes its window and dims through the display's colour table instead. Text boost returns when you're done.

This is stroke detection, not OCR, which is too slow to follow scrolling.

## Limitations

- Icons, thin lines and some detail in images are brightened too. Text over photos may not be.
- The text mask runs slightly behind the screen, so text can ghost during fast scrolling.
- Inkglow darkens the picture, not the backlight, so set the display itself to its lowest brightness first.
- "Dim the pointer too" uses the display's colour table, so it may conflict with other apps that do, such as f.lux.
- To use a keyboard's brightness keys on a Mac without a built-in display, first turn off the brightness shortcuts in System Settings > Keyboard > Keyboard Shortcuts > Display.
- macOS shows its screen recording indicator while text boost is on, and may ask you to renew permission from time to time.
- Protected video can't be captured, so it is only shaded.

## Test

```bash
make test
```

This runs the real shader on a generated test card and checks the result. To try it on a screenshot:

```bash
dist/Inkglow.app/Contents/MacOS/Inkglow --render in.png out.png 0.95 0.6 0.5
```

The numbers are shade, text brightness and contrast, from 0 to 1.
