# Latch

A small menu bar app that puts a Touch ID, iPhone or PIN lock on any macOS app.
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
- While the prompt is up, a frosted cover hides every display. Cancel, Esc or
  switching to another app removes it. Turn it off with "Cover the screen
  while locked" in Settings.
- A paired iPhone can unlock too: choose Use iPhone, scan the QR code with the
  Latch Remote app, and approve with Face ID.
- Five wrong PINs locks every PIN prompt for 30 seconds.
- "Take a photo" in Settings can be never, after 2 failed attempts (the
  default), or every time a locked app is opened, before anything is typed.
  Opening an app that is still unlocked takes none. The last choice includes
  you and adds up; nothing is deleted for you.
- After 2 failed attempts in a row (and every 2 after that), Latch takes a
  photo with no window or sound and saves it in `~/.latch/photos`. A rejected
  Touch ID prompt counts too. File names start with `opened` or `failed`.
- Quitting Latch can require the PIN, so someone cannot just quit the
  locker to get in.
- "Restart Latch if it is killed" (off by default) has launchd bring Latch
  back after a force quit or crash, with everything locked. Keep Latch.app in
  `/Applications` before turning it on.
  If you replace Latch with a copy signed differently, quit it first, then open
  the new one: it takes about 20 seconds to set this up again, then restarts and
  locks your apps.
- Settings and the activity log need the PIN each time they are opened, and
  close when you leave the Mac or choose Lock All Now.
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

## Activity log

Choose Activity Log in the menu, or in Settings. It needs the PIN each time,
and closes when you leave the Mac or choose Lock All Now. It records:

- Unlock requests, unlocks and how (PIN, Touch ID, or which iPhone),
  cancellations, and when and why everything locked again.
- Wrong PINs, lockouts, rejected Touch ID and rejected iPhone approvals. Never
  what was typed.
- Photos, with the picture, and why a photo could not be taken.
- iPhones added and removed, alerts sent or failed, PIN changes, every setting
  changed, and apps added or removed.
- Latch starting (with its settings at the time), quitting, or ending without
  quitting, such as being killed.
- Settings opened, and the log being opened, exported, cleared or trimmed.

Filter by category, period, warnings or text, and export what is shown as CSV
or JSON. Entries are kept for 1 year unless you change it. Photos are separate
and are never deleted by Latch.

Each entry is chained to the one before with a keyed hash. The key and the
position of the last entry are in the Keychain, so changing, removing, adding
or reordering entries in the file shows as a red bar. This makes tampering
evident, not impossible: someone with your login password who also deletes the
Keychain item can start a fresh, empty log, and Latch cannot record what
happens while it is not running.

Using an app that is still unlocked is not recorded.

## Unlocking with an iPhone

Latch Remote (iOS 17 or later) is the `LatchRemote` scheme in
`Latch.xcodeproj`. Connect your iPhone, select it, and press Run.

1. In Latch Settings on the Mac, choose Add iPhone and enter your PIN.
2. In Latch Remote, choose Scan Code and scan it. Use the app itself for this
   code, not the Camera app.
3. Allow local network access on both devices when asked.

After that, choose Use iPhone in the lock prompt and scan. Unlock codes can
also be scanned with the Camera app.

How it is protected:

- An unlock code works once, for 60 seconds, for one app. It is signed by the
  Mac, so the phone refuses forged or altered codes.
- The phone answers with a key kept in its Secure Enclave. Each use needs Face
  ID or Touch ID; the iPhone passcode does not work. Changing the enrolled
  faces disables the key, and the phone must be added again.
- The Mac listens on the network only while a code is on screen. It stops when
  you cancel, switch away, or the Mac locks. No server or account is involved.
- The PIN always works. Lost phone: remove it in Settings; it stops at once.

Limits: both devices must be on the same network or close together, and some
guest or office networks block devices from seeing each other. Being on the
same network does not prove the phone is beside the Mac, so only approve a
code you scanned yourself.

## Locking from an iPhone

Latch Remote can lock every protected app, or one, on any network. Off by default. It
goes through your own iCloud, like alerts, and needs the same builds and the
same iCloud account on both devices (see Alerts below).

1. If your iPhone was added before this existed, remove it in Latch Settings
   and add it again.
2. Turn on "Allow locking from iPhone" in Latch Settings and enter your PIN.
3. In Latch Remote, tap Lock All Apps, or Lock One App to choose.

How it works:

- The command is signed by a key in the Secure Enclave that the Mac accepts for
  locking only. It needs no Face ID, so anyone holding the unlocked iPhone can
  lock your apps, but not unlock them.
- Latch Remote shows "Locked" only after the Mac has signed a reply.
- Lock One App shows the list the Mac last sent, with its time. It may be out of
  date, so locking is offered for every app on it.
- The Mac checks every 5 seconds while an app is unlocked or visible, and every
  5 minutes when all are locked.
- Alerts have buttons to lock the app or all apps, and Siri and Shortcuts have
  "Lock All Apps on Mac". Add a shortcut with it to the Home Screen, Control
  Center or the Action button. All need the iPhone unlocked.
- If the Mac is offline, the command waits, and locks when it is back, for up to
  a day. A sleeping Mac is already locked.
- It hides apps, like Lock All Now, and closes Settings and the activity log. It does not lock the Mac, and the PIN and
  Touch ID still unlock at the Mac. Someone who turns off the network or gets
  past Latch (see Honest limits) gets past this too.

## Alerts on your iPhone

Latch can alert your iPhone when someone fails to unlock an app, or every time
a locked app is opened, with the photo if one is taken. Off by default. The
alert goes through your own iCloud, so the phone can be anywhere.

1. Sign in to your developer account in Xcode > Settings > Accounts.
2. Run `sh Scripts/make-cloud-app.sh` and use that `Latch.app`. The plain
   `make-app-bundle.sh` build works, but without alerts.
3. Run the `LatchRemote` scheme on your iPhone, open Alerts and turn it on.
4. On the Mac, choose when under "Alert my iPhone" in Settings.

Both devices need the same iCloud account. Details and limits:

- Alerts are kept on disk while the Mac is offline and sent later. Someone who
  turns off the network first delays them, and Latch cannot report that the
  Mac went offline.
- Apple does not promise that a notification arrives at once, or at all.
- The app's name, Mac's name, time and any photo go to your private iCloud
  database and stay until you delete them in Latch Remote. The text of the
  notification passes through Apple's push service. While locking from iPhone
  is on, the app's and Mac's identifiers do too, for the alert's buttons.
- "Every time" includes you.
- Builds signed for development use iCloud's development environment, and
  distributed ones use production. Alerts do not cross between them.

## Honest limits

Latch is a deterrent, not security.

- Anyone who can quit Latch bypasses it. "Require PIN to quit" raises the
  bar, and "Restart Latch if it is killed" undoes a force quit within
  seconds. Anyone who deletes the app, turns it off in System Settings >
  Login Items, unloads it with `launchctl`, or changes Latch's own settings
  still gets past it. launchd waits up to 10 seconds between restarts.
- A restart clears the count of wrong PINs and the 30-second lockout.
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
- A locked app that is launching can flash on screen for a fraction of a
  second before Latch hides it. The screen cover hides that flash, but not from
  tools that record a single window.
- The lock card floats above everything, including full-screen apps. If
  that annoys you, the lock still holds: the protected app stays hidden
  until you unlock it.

## What is stored where

- PIN hash: Keychain, service `com.mlynn.latch`, account `pin`.
- Locked app list and settings: UserDefaults for `com.mlynn.latch`.
- Activity log: `~/Library/Application Support/Latch/log`, readable only by you.
  Its key: Keychain, account `activity-log`.
- Photos: `~/.latch/photos`, readable only by you.
- Paired iPhones and the Mac's signing key: Keychain, service
  `com.mlynn.latch`, accounts `phones` and `mac-identity`.
- Alerts waiting to be sent: `~/Library/Application Support/Latch`.
- The newest lock command from each iPhone: Keychain, account `remote-history`.
- No server of ours and no analytics. The network is used to answer a paired
  iPhone on the local network while a code is on screen and, only if you turn
  on alerts or locking from iPhone, to use your iCloud. Lock commands, replies
  and the list of locked apps are encrypted there. Commands and replies are
  deleted once answered and read, and the list when you turn locking off. A reply the
  iPhone never reads is deleted after a day, when Latch next starts.

## Sharing it

Latch is not sandboxed and is not in the App Store, which is what lets it
hide other apps. To share it, build with Developer ID, then notarize:

```sh
sh Scripts/make-release-app.sh
ditto -c -k --keepParent Release/Latch.app Release/Latch.zip
xcrun notarytool submit Release/Latch.zip --keychain-profile "notary" --wait
xcrun stapler staple Release/Latch.app
```

Developer ID builds use iCloud's production environment, development builds
(Xcode and `make-cloud-app.sh`) use the development one, and alerts do not
cross between them. For alerts with a Developer ID build, install Latch Remote
as an Ad Hoc build, on an iPhone registered in the developer account:

```sh
sh Scripts/make-adhoc-remote.sh   # makes Release/LatchRemote.ipa
xcrun devicectl device install app --device <device> Release/LatchRemote.ipa
```

For TestFlight and the App Store, `sh Scripts/make-testflight-remote.sh` builds it,
and `--upload` sends it to App Store Connect. See [docs/testflight.md](docs/testflight.md).

After changing builds, turn alerts off and on again in Latch Remote. The schema is already in
production; after changing it, deploy it again in CloudKit Console.

## Files

- `Package.swift` - SwiftPM package, macOS 13+, no dependencies.
- `Sources/Latch/main.swift` - entry point.
- `Sources/Latch/AppDelegate.swift` - launch, settings window, quit guard.
- `Sources/Latch/Locker.swift` - watches app activation, hides and locks.
- `Sources/Latch/UnlockSessions.swift` - which apps are unlocked, for how long.
- `Sources/Latch/LockWindowController.swift` - the lock card, Touch ID, PIN.
- `Sources/Latch/RestartGuard.swift` - restart after a kill, via launchd.
- `Assets` - the app icons.
- `LaunchAgents` - the launchd agent that goes inside `Latch.app`.
- `Sources/Latch/ScreenCover.swift` - the frosted cover behind the prompt.
- `Sources/Latch/Alert*.swift`, `SecurityEvents.swift` - iPhone alerts.
- `Sources/Latch/ActivityLog` - the log, its viewer and export.
- `Sources/Latch/KeychainItem.swift` - Keychain access.
- `Sources/Latch/PINGate.swift` - checks PINs, counts failures.
- `Sources/Latch/IntruderCamera.swift` - the photo after failed attempts.
- `Sources/Latch/PINPrompt.swift` - the PIN alert for quitting and adding a phone.
- `Sources/Latch/Phone*.swift` - iPhone pairing, listener, storage, settings.
- `Sources/Latch/RemoteCommandReceiver.swift`, `RemoteExchange.swift`, `RemoteProblems.swift` - lock
  commands from an iPhone.
- `Sources/Latch/Shared` - the protocol, compiled into both apps.
- `Sources/LatchRemote` - the iPhone app.
- `Sources/Latch/PINStore.swift` - Keychain PIN storage.
- `Sources/Latch/StatusBarController.swift` - menu bar icon and menu.
- `Sources/Latch/SettingsView.swift` - SwiftUI settings.
- `Sources/Latch/SettingsWindowController.swift` - asks for the PIN before Settings.
- `Tests/LatchTests` - unit tests, run with `swift test`.
- `Scripts/make-app-bundle.sh` - builds a `Latch.app` bundle.
