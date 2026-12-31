# Bedtime

Bedtime is a Mac sleep timer with a Dock window and a menu-bar shortcut. It
keeps your Mac awake for the time you set, lets the display sleep, then asks
macOS to put the Mac to sleep.

## Screenshots

| Choose a duration and see your last sleep · Light | Extend or cancel from the menu bar · Dark |
| :---: | :---: |
| [<img src="docs/screenshots/bedtime-idle-light.png" width="404" alt="Bedtime’s main window showing 30-minute, 1-hour, 2-hour, and 4-hour presets, a Custom button, and a navy ticket reading Last sleep, Today at 2:01 AM.">](docs/screenshots/bedtime-idle-light.png) | [<img src="docs/screenshots/bedtime-active-dark.png" width="364" alt="Active Bedtime popover showing sleep scheduled for 11:30 PM, about 30 minutes remaining, with Cancel Timer and +15 min buttons.">](docs/screenshots/bedtime-active-dark.png) |

Rendered offscreen from Bedtime’s native UI. The times are examples.

## Install from a disk image

Bedtime requires **macOS 14 or later** and runs on Apple silicon and Intel Macs.
To install from a `Bedtime-<version>.dmg`, open the image, drag **Bedtime** onto
**Applications**, eject the image, and open Bedtime from Applications. To keep
the icon in the Dock after quitting, Control-click it and choose **Options →
Keep in Dock**.

Published disk images are on the [Releases page](https://github.com/developer-az/bedtime-for-mac/releases).
The DMG is ad-hoc signed and unnotarized. Gatekeeper may block the first launch of a downloaded copy marked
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

Bedtime opens its main window when launched. Click the moon in the menu bar for
the same timer, or Control-click the Dock icon to start, extend, or cancel it.

Choose 30 minutes, 1 hour, 2 hours, or 4 hours, or choose **Custom…** to enter
1–1440 whole minutes. Before it says sleep is scheduled, Bedtime checks that
macOS is holding its keep-awake request and that it can reach power management.
If either check fails, it says why and sets no timer. These checks can’t
guarantee that macOS will accept the sleep request later.

While a timer runs:

- **+15 min** moves sleep 15 minutes later, as often as you like. It’s
  unavailable when the result would be more than 24 hours away.
- Choose a new duration to replace the timer, or **Cancel Timer** to stop it.
- The timer keeps running if you close the window, lock the Mac, or turn off the
  display. Bedtime prevents only idle system sleep.
- Quitting Bedtime or any system sleep, such as closing the lid, ends the timer.

At zero, Bedtime asks macOS for normal system sleep. When macOS confirms that
sleep is starting, Bedtime keeps a small receipt, such as **Last sleep: Today at
2:01 AM**, and shows it the next time no timer is set. It keeps only the latest
one, on your Mac. Sleep you start yourself doesn’t leave a receipt, unless it
begins within 15 seconds of Bedtime’s own request.

If macOS refuses the request, or accepts it but doesn’t start sleeping within 15
seconds, Bedtime marks its menu-bar item with a warning. The details stay in the
window and popover until you dismiss them or set a new timer.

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
It takes a few seconds, creates and releases real idle sleep assertions, and
substitutes fake sleep requests and notifications. It keeps its test receipt
apart from yours and does not exercise physical sleep, display sleep, or lock.

## License

Bedtime is available under the [MIT License](LICENSE).
