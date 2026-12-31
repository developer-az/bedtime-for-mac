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

## Updates

Bedtime 1.3.0 and later update themselves. Earlier versions need one manual
download from the Releases page.

- **When it checks:** when you launch it, open its window or menu-bar popover, or
  the display wakes, about once a day at most. There is no repeating timer, so
  if none of those happen, it doesn’t check.
- **When it installs:** ten seconds after no timer, sleep request, error, window,
  or popover is left, or when you quit. A minimized or hidden window counts as
  open. Bedtime then restarts in the menu bar without opening its window.
- **What it contacts:** only this repository’s releases on `github.com`, which
  sends downloads through GitHub’s file host. Requests say “Bedtime” and carry no
  identifiers, version, or cookies. GitHub sees your IP address, as any site does.
- **What it trusts:** only a release signed with this project’s update key. It
  also checks the download’s hash, version, bundle ID, macOS requirement,
  architectures, and code signature, and refuses older versions.

To turn this off, click the Bedtime window or the moon in the menu bar, then
uncheck **Bedtime → Update Automatically**. **Check for Updates…** in the same menu
still works. If Bedtime can’t replace its own copy, such as when it runs from the
disk image, it shows a **Download…** link instead.

If a new version doesn’t start, Bedtime puts the previous one back. If even that
fails, it keeps the previous one in `~/Library/Application Support/Bedtime`,
unless an earlier one is already there.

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

## Release an update

Installed copies accept only updates signed with the project’s Ed25519 key. The
private key is in the maintainer’s login Keychain as **Bedtime update signing
key**; its public half is in `Updater.swift`.

Nothing may read the key silently, so signing shows one Keychain prompt. Enter the
login password and choose **Allow**, not **Always Allow**, which would let any
Swift script use the key from then on.

1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`.
2. Run `bash package.sh` and answer the prompt with **Allow**. With the key, it
   also writes `dist/Bedtime-<version>.aar` and `dist/Bedtime-update.txt`.
3. Publish a release tagged `v<version>`, marked as latest, with all three files
   attached. Attach them before publishing: copies that check in between find no
   update and try again the next day.

Back up the key: in Keychain Access, open **Bedtime update signing key**, select
**Show password**, and save the text in a password manager. To restore it, add a
password item with that name, the account `io.github.developer-az.bedtime`, and
the saved text. If the key is lost, installed copies can’t accept another update,
and everyone must download a build with a new key by hand. If it leaks, replace
it the same way. A fork needs its own URLs in `Updater.swift` and its own key:
`xcrun swift -suppress-warnings sign-update.swift create-key`.

## Self-check

Run the safe self-check with `./Bedtime.app/Contents/MacOS/Bedtime --self-check`.
It takes a few seconds, creates and releases real idle sleep assertions, and
substitutes fake sleep requests and notifications. Update checks use throwaway
keys and temporary copies of the app, without the network. It keeps its test
receipt apart from yours and does not exercise physical sleep, display sleep, or
lock.

## License

Bedtime is available under the [MIT License](LICENSE).
