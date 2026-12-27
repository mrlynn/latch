# TestFlight and App Store: what to enter

What goes into App Store Connect. On 2026-12-01 the test information was saved and build
4 was added to the external group Beta Testers and submitted for Beta App Review, with
"Sign-in required" off. Apple approved it on 2026-12-02, and the group got a public link,
open to anyone with no tester limit: https://testflight.apple.com/join/XW2S64Dp. Change
or turn it off under Manage, next to Public Link, in the group.

- Privacy policy: https://applatch.app/privacy
- Marketing: https://applatch.app. The beta description and review notes link to
  https://latch.mlynn.dev/download, the same site.

## Order

1. Done: the App Store Connect record, for the bundle id `com.mlynn.latch.remote`. Its
   name is App Latch Remote, because Latch Remote was taken. On the iPhone the app is
   still called Latch Remote.
2. `sh Scripts/make-testflight-remote.sh --upload`
3. Done: the Internal group, with one tester and automatic distribution off. Build 4
   kept the pairing of the Ad Hoc copy, and Lock All worked on 2026-12-01.
4. Done: the Mac download and the privacy policy are public, on the site
   (`~/code/latch-web`).
5. Build 3 failed processing (error 90626): an App Intent description cannot contain
   "mac". Uploading succeeds first, so check the status in TestFlight afterwards.
6. Raise `CURRENT_PROJECT_VERSION` in `project.yml`'s `remoteVersion` group before each
   upload; it covers the watch app too. Builds expire after 90 days.

## Your declarations

You make these, so check them.

- **Encryption.** `ITSAppUsesNonExemptEncryption` is false: the app uses only
  Apple's cryptography, to sign and authenticate, and encrypted CloudKit fields.
- **Privacy.** "Data Not Collected", and no tracking: we run no server and cannot read
  a user's private iCloud database. The privacy manifest says the same, and
  gives CA92.1 for `UserDefaults`.

## Subtitle

Lock and unlock Mac apps

## Description

Latch Remote is the companion to Latch, a menu bar app that locks apps on your Mac.
It needs Latch on a Mac with macOS 13 or later.

- Unlock a locked app by scanning a code on your Mac and using Face ID or Touch ID.
- Lock every protected app, or one, from any network.
- Get an alert when someone fails to open a locked app, with a photo if you choose.
- Lock all apps with Siri and Shortcuts.

No account and no server of ours. Alerts and locking use your own iCloud. Latch is a
deterrent: it hides apps, and does not encrypt them or lock your Mac.

## Beta app description (saved)

Latch Remote is the companion to Latch, a menu bar app that locks apps on your Mac. It
needs Latch 0.2.1 or later on a Mac with macOS 13 or later, from
https://latch.mlynn.dev/download

Pair with Latch on your Mac, then try: unlocking by scanning a code with Face ID; Lock
All Apps; locking one app; the buttons on an alert; Siri and Shortcuts. Try Wi-Fi and
cellular. For locking and alerts, sign in to the same iCloud account on both devices. If
it does not lock, tell us what the screen said and the time.

No account and no server of ours: alerts and locking use your own iCloud. Latch is a
deterrent: it hides apps, and does not encrypt them or lock your Mac.

## What to test (build 4)

Pair with Latch 0.2.1 on your Mac, then try: unlocking by scanning a code; Lock All Apps;
locking one app; the buttons on an alert; Siri and Shortcuts. Try Wi-Fi and cellular. For
locking and alerts, sign in to the same iCloud account on both devices. If it does not
lock, tell us what the screen said and the time.

## Review notes

Saved. A video of pairing, unlocking and locking would help; none is linked yet.

Latch Remote is the companion to Latch, a notarized menu bar app for macOS 13 or later.
Download it from https://latch.mlynn.dev/download

1. On a Mac, open Latch, set a PIN and add an app, such as Calculator.
2. In Latch, Settings > Add iPhone, enter the PIN, and scan the code in Latch Remote.
   Allow the camera and the local network. Both devices must be on one network.
3. Open Calculator on the Mac, choose Use iPhone, and scan to unlock it.
4. To lock from the phone: turn on "Allow locking from iPhone" in Latch's Settings,
   sign in to the same iCloud account on both devices, then tap Lock All Apps in Latch
   Remote.

No account is needed in the app. It never controls a Mac that has not been paired by
scanning a code on its screen after entering its PIN.
