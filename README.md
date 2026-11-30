# Latch

A small menu bar app that puts a Touch ID or PIN lock on any macOS app.
Built because macOS has no built-in per-app password lock.

## How it works

Latch watches for your chosen apps coming to the front. When one does, it
hides the app and shows a prompt styled like a macOS permission dialog. Unlock with Touch ID or your PIN and
the app comes back. By default it asks once per session: the app stays
unlocked until it quits, the Mac locks, sleeps or switches user, the screen
saver starts or the display sleeps, Latch quits, or you choose Lock All Now.
Leaving the Mac in any of those ways also hides every protected app, so its
windows are not left readable.

"Ask again" in Settings changes that to a timeout (1 minute to 4 hours,
counted from when you switch away) or to every time you return to the app.
Changing it locks everything again.

- Menu bar only, no Dock icon.
- PIN is stored as a salted, stretched hash in the Keychain, never in plain
  text. There is no PIN recovery by design.
- Touch ID unlock is offered automatically when enabled.
- Five wrong PINs locks every PIN prompt for 30 seconds.
- After 2 failed attempts in a row (and every 2 after that), Latch takes a
  photo with no window or sound and saves it in `~/.latch/photos`. A rejected
  Touch ID prompt counts too. Turn it off in Settings.
- Quitting Latch can require the PIN, so someone cannot just quit the
  locker to get in.
- Launch at login via SMAppService.

## Build and run

Requires Xcode 15 or later, macOS 13 or later.

Open the package in Xcode and press Run:

```sh
open Package.swift
```

Or build from the terminal and wrap the binary in an app bundle:

```sh
sh Scripts/make-app-bundle.sh
open Latch.app
```

Drag `Latch.app` to `/Applications` to keep it. For daily use, turn on
"Open at login" in Settings.

## First run

1. Set a PIN. Settings opens automatically the first time.
2. Grant Accessibility access when asked. The core lock works without it,
   but Accessibility lets Latch hide locked apps reliably.
3. Allow camera access when asked, if you want photos of failed attempts.
   This needs Latch to run as `Latch.app` (the Xcode project or the script),
   not the bare binary from `Package.swift`.
4. Add the apps you want to lock. Quit the target app first, then relaunch
   it to confirm the lock card appears.

## Honest limits

Latch is a deterrent, not security.

- Anyone who can quit Latch bypasses it. "Require PIN to quit" raises the
  bar, but anyone who can kill the process in Activity Monitor or delete
  the app gets past it.
- It does not encrypt anything. Someone with your login password can read
  your files directly. FileVault plus a strong account password is the real
  answer for that.
- A 4-6 digit PIN is guessable. Use Touch ID where you can, and pick a
  longer PIN if the app matters.
- Photos are not fully invisible: the camera light and the menu bar camera
  indicator come on for a second or two, and apps cannot turn them off. Only
  built-in and USB cameras are used, not an iPhone or a virtual camera. With
  the lid closed or no camera, nothing is taken. Anyone using your Mac account
  can open or delete the photos. Check your local rules before photographing
  other people.
- The lock card floats above everything, including full-screen apps. If
  that annoys you, the lock still holds: the protected app stays hidden
  until you unlock it.

## What is stored where

- PIN hash: Keychain, service `com.mlynn.latch`, account `pin`.
- Locked app list and settings: UserDefaults for `com.mlynn.latch`.
- Photos of failed attempts: `~/.latch/photos`, readable only by you.
- Nothing leaves your Mac. No network access, no account, no analytics.

## Sharing it

Latch is not sandboxed and is not in the App Store, which is what lets it
hide other apps. Before sharing it with anyone, sign it with your
Developer ID and notarize it:

```sh
codesign --force --options runtime --entitlements Latch.entitlements --sign "Developer ID Application: Your Name" Latch.app
xcrun notarytool submit Latch.app --keychain-profile "notary" --wait
xcrun stapler staple Latch.app
```

## Files

- `Package.swift` - SwiftPM package, macOS 13+, no dependencies.
- `Sources/Latch/main.swift` - entry point.
- `Sources/Latch/AppDelegate.swift` - launch, settings window, quit guard.
- `Sources/Latch/Locker.swift` - watches app activation, hides and locks.
- `Sources/Latch/UnlockSessions.swift` - which apps are unlocked, for how long.
- `Sources/Latch/LockWindowController.swift` - the lock card, Touch ID, PIN.
- `Sources/Latch/PINGate.swift` - checks PINs, counts failures.
- `Sources/Latch/IntruderCamera.swift` - the photo after failed attempts.
- `Sources/Latch/PINStore.swift` - Keychain PIN storage.
- `Sources/Latch/StatusBarController.swift` - menu bar icon and menu.
- `Sources/Latch/SettingsView.swift` - SwiftUI settings.
- `Tests/LatchTests` - unit tests, run with `swift test`.
- `Scripts/make-app-bundle.sh` - builds a `Latch.app` bundle.
