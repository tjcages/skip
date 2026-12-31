<p align="center"><img src="Resources/Skip.png" width="128" alt="Skip's orange fast-forward key"></p>

<h1 align="center">Skip</h1>

<p align="center">Faster macOS Spaces switching with trackpad swipes and Control + arrow keys.</p>

A short flick moves one desktop. Keep dragging to cross several, or stop partway and lift to peek. Skip lets the Dock draw the transition, so the windows you see are live.

Skip runs in the background without a menu bar icon. Open Skip again to change settings, pause, or quit.

## [Download Skip for Mac](https://github.com/tjcages/skip/releases/latest/download/Skip.dmg)

The signed, Apple-notarized installer requires an Apple silicon Mac running macOS 27 or later.

1. Open **Skip.dmg** and drag **Skip** into Applications.
2. Open Skip. Drag the orange key from the floating card into the Accessibility list in System Settings and turn on Skip.
3. Skip starts at login from then on. Turn off **Launch at login** in its settings if you don't want that.

You need at least two desktops. In System Settings → Trackpad → More Gestures, enable **Swipe between full-screen applications**.

## How it feels

Choose **Gentle**, **Balanced**, or **Snappy** for a live slide. **Instant** jumps one Space per swipe without animation. It keeps your slide settings for when you switch back.

**Control + ←** and **Control + →** use your preset and release speed. The keyboard has no flick velocity, so adaptive speed only affects swipes. Skip respects disabled or reassigned Mission Control shortcuts. Turn off the keyboard option in Skip to keep the macOS timing.

With an animated preset you can do the following.

- **Peek** by holding a partial swipe and lifting. Drag back to undo a move.
- **Scrub** by continuing a long swipe past a desktop boundary without lifting.
- **Flick** to finish a slide quickly. A slow release gives you a gentler landing.

The defaults are Balanced, 0.8× sensitivity, and 1× release speed. Momentum and wraparound are off. Click **Show more gestures** and turn on wraparound to travel from the last desktop to the first, or the other way around.

<p align="center"><img src="docs/settings.png" width="455" alt="Skip settings with the four presets, sensitivity, and gesture controls"></p>

## Permissions and compatibility

Skip uses Accessibility to handle horizontal Spaces gestures and the two Control-arrow shortcuts, and send adjusted gestures to the Dock. It uses private macOS APIs to read the desktop order and trigger trackpad feedback. A macOS update can change those APIs. Haptics depend on your hardware.

Skip doesn't capture your screen, record keystrokes, or send data over the network. If a gesture behaves unexpectedly, open Skip and click **Pause** to return to standard macOS swipes and shortcuts. To uninstall, turn off **Launch at login**, quit Skip, and move it to the Trash.

## Build from source

[Download the source](https://github.com/tjcages/skip/archive/refs/heads/main.zip) or clone this repo. Install Xcode or its Command Line Tools, then run these commands in the project folder.

```sh
./scripts/build
open build
```

The first build also fetches [menubar-app-settings](https://github.com/tjcages/menubar-app-settings), the settings window. Drag Skip into Applications. Local builds use an ad hoc signature by default. If you rebuild, macOS may ask you to grant Accessibility again.

## Building a release

Set `SKIP_SIGN_IDENTITY` to a Developer ID Application signing identity and `SKIP_NOTARY_PROFILE` to a Keychain profile configured with Apple's `notarytool`. Run `./scripts/dmg` to sign, notarize, staple and verify the disk image. The result is `build/Skip.dmg`. Use `./scripts/dmg --local` for a signed, unnotarized test image.

The bundle identifier retains the original QuickSwipe name so existing installations keep their settings.

## Credits

Skip builds on [noswoosh](https://github.com/mmathys/noswoosh) for Dock gesture handling and [Interspace](https://github.com/cnrad/interspace) for the previews in its settings. [Thrum](https://github.com/aonetimeusername/thrum) informed the trackpad haptics implementation.

[MIT license](LICENSE) · [Third-party notices](Resources/Notices.txt)
