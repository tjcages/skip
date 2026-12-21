<p align="center"><img src="Resources/Skip.png" width="128" alt="Skip's orange fast-forward key"></p>

<h1 align="center">Skip</h1>

<p align="center">Faster trackpad swipes between macOS Spaces.</p>

A short flick moves one desktop. Keep dragging to cross several, or stop partway and lift to peek. Skip lets the Dock draw the transition, so the windows you see are live.

Skip runs in the background without a menu bar icon. Open Skip again to change the settings, pause, or quit.

## Install from source

[Download the source](https://github.com/tjcages/skip/archive/refs/heads/main.zip) or clone this repo. The notarized installer is still pending.

Tested on Apple silicon with macOS 27.2 and a built-in trackpad. You need macOS 27 or later, Xcode or its Command Line Tools, and at least two desktops. In System Settings → Trackpad → More Gestures, enable **Swipe between full-screen applications**.

1. Open Terminal in the project folder and build the app.

   ```sh
   ./scripts/build
   open build
   ```

2. Drag **Skip** into Applications and open it.
3. Drag the orange key from the floating card into the Accessibility list in System Settings. Turn on Skip.
4. Open Skip again and enable **Launch at login** if you want it to start automatically.

Local builds use an ad hoc signature by default. If you rebuild, macOS may ask you to grant Accessibility again.

## How it feels

- **Peek** by holding a partial swipe and lifting. Drag back to undo a move.
- **Scrub** by continuing a long swipe past a desktop boundary without lifting.
- **Flick** to finish a slide quickly. A slow release gives you a gentler landing.

The defaults are Balanced, 0.8× sensitivity, and 1× release speed. Momentum and wraparound are off. You can turn on wraparound to travel from the last desktop to the first, or the other way around.

<p align="center"><img src="docs/settings.png" width="455" alt="Skip settings showing Balanced, sensitivity, and gesture controls"></p>

## Permissions and compatibility

Skip uses Accessibility to intercept horizontal Spaces gestures and send adjusted gestures to the Dock. It uses private macOS APIs to read the desktop order and trigger trackpad feedback. A macOS update can change those APIs. Haptics depend on your hardware.

Skip doesn't capture your screen, record keystrokes, or send data over the network. If a gesture behaves unexpectedly, open Skip and click **Pause** to return to standard macOS swipes. To uninstall, turn off **Launch at login**, quit Skip, and move it to the Trash.

## Building a release

Set `SKIP_SIGN_IDENTITY` to a Developer ID Application signing identity and `SKIP_NOTARY_PROFILE` to a Keychain profile configured with Apple's `notarytool`. Run `./scripts/dmg` to sign, notarize, staple and verify the disk image. The result is `build/Skip.dmg`. Use `./scripts/dmg --local` for a signed, unnotarized test image.

The bundle identifier retains the original QuickSwipe name so existing installations keep their settings.

## Credits

Skip builds on [noswoosh](https://github.com/mmathys/noswoosh) for Dock gesture handling and [Interspace](https://github.com/cnrad/interspace) for the settings panel and previews. [Thrum](https://github.com/aonetimeusername/thrum) informed the trackpad haptics implementation.

[MIT license](LICENSE) · [Third-party notices](Resources/Notices.txt)
