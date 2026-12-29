# Bedtime

Bedtime is a Mac sleep timer with a Dock window and a menu-bar shortcut. It
keeps your Mac awake for the time you set, lets the display sleep, then asks
macOS to put the Mac to sleep.

## Screenshots

| Choose a duration in the main window · Light | Review or cancel from the menu bar · Dark |
| :---: | :---: |
| [<img src="docs/screenshots/bedtime-idle-light.png" width="404" alt="Bedtime’s main window showing 30-minute, 1-hour, 2-hour, and 4-hour presets and a Custom button.">](docs/screenshots/bedtime-idle-light.png) | [<img src="docs/screenshots/bedtime-active-dark.png" width="364" alt="Active Bedtime popover showing sleep scheduled for 11:30 PM, about 30 minutes remaining, and a Cancel Timer button.">](docs/screenshots/bedtime-active-dark.png) |

Rendered offscreen from Bedtime’s native UI. The scheduled time is an example.

## Install from a disk image

Bedtime requires **macOS 14 or later** and runs on Apple silicon and Intel Macs.
To install from a `Bedtime-<version>.dmg`, open the image, drag **Bedtime** onto
**Applications**, eject the image, and open Bedtime from Applications. To keep
the icon in the Dock after quitting, Control-click it and choose **Options →
Keep in Dock**.

There is no public release download yet. The DMG is ad-hoc signed and
unnotarized. Gatekeeper may block the first launch of a downloaded copy marked
as quarantined; a build you make locally does not need this step.

If macOS can’t verify the downloaded app and you trust the copy, first try
opening Bedtime from Applications. After the alert, go to **System Settings →
Privacy & Security**, scroll down, and click **Open Anyway** for Bedtime. Confirm
with **Open** when prompted. See [Apple’s first-launch instructions](https://support.apple.com/en-us/102445#openanyway).

## Build and run

You'll need macOS 14 or later and Apple Command Line Tools with Swift 6.

```sh
git clone https://github.com/developer-az/bedtime-for-mac.git
cd bedtime-for-mac
bash build.sh
open Bedtime.app
```

The build contains both `arm64` and `x86_64` and is ad-hoc signed by default.

Bedtime opens its main window when launched. Closing or minimizing it leaves
the timer running; click the Dock icon to bring it back. Click the moon in the
menu bar for quick access to the same timer.

Choose 30 minutes, 1 hour, 2 hours, or 4 hours, or choose **Custom…** to enter
1–1440 whole minutes. Bedtime shows the scheduled local time and a remaining-time
snapshot. Choose **Cancel Timer** to stop or set a new duration to replace it.

While a timer runs, Bedtime prevents idle system sleep. Your display,
screensaver, and lock settings work as usual. Cancel Timer, Quit, or a system
sleep such as closing the lid ends the timer. At zero, Bedtime asks macOS for
normal system sleep. If macOS returns an error, Bedtime marks its menu-bar item
with a warning and shows the details in the popover.

## Package a DMG

Run `bash package.sh` to build `dist/Bedtime-<version>.dmg` and print its SHA-256
checksum. This stages a separate app and leaves the project’s `Bedtime.app`
alone. To regenerate the committed icon, run `xcrun swift Resources/make-icon.swift`.

Developer ID is optional. If you have a **Developer ID Application** identity
in your Keychain and credentials stored with `xcrun notarytool store-credentials`,
set `BEDTIME_SIGN_IDENTITY` to the full identity name and `BEDTIME_NOTARY_PROFILE`
to the stored profile, then run `bash package.sh`. This enables hardened-runtime
signing for the app and notarizes and staples the app and DMG. Without those
credentials, use the local build above.

## Self-check

Run the safe self-check with `./Bedtime.app/Contents/MacOS/Bedtime --self-check`.
It creates and releases a real idle sleep assertion for less than a second
under normal conditions and substitutes a fake sleep request. It does not
exercise physical sleep, display sleep, or lock.

## License

Bedtime is available under the [MIT License](LICENSE).
