# Bedtime

Bedtime is a macOS menu-bar sleep timer. To build and launch it from a fresh
checkout, you'll need macOS 14 or later and Apple Command Line Tools with Swift 6.

```sh
git clone https://github.com/developer-az/bedtime-for-mac.git
cd bedtime-for-mac
bash build.sh
open Bedtime.app
```

The build uses the current Mac’s architecture and ad-hoc signs the bundle.

You can also double-click `Bedtime.app` in Finder. Click the Bedtime moon in the
menu bar to open the popover. Choose 30 minutes, 1 hour, 2 hours, or 4 hours, or
choose **Custom…** to enter 1–1440 whole minutes and select **Set Timer**.
The popover shows the local sleep time and how much time was left when you opened
it. Choose **Cancel Timer** to stop, or set a different duration to replace the
current timer.

While a timer runs, Bedtime prevents idle system sleep. Your display,
screensaver, and lock settings work as usual. Cancel Timer, Quit, or a system
sleep such as closing the lid ends the timer. At zero, Bedtime asks macOS for
normal system sleep. If macOS returns an error, Bedtime marks its menu-bar item
with a warning and shows the details in the popover.

## Self-check

Run the safe self-check with `./Bedtime.app/Contents/MacOS/Bedtime --self-check`.
It creates and releases a real idle sleep assertion for less than a second
under normal conditions and substitutes a fake sleep request. It does not
exercise physical sleep, display sleep, or lock.
