# TestFlight and App Store: what to enter

Drafts for App Store Connect. Build 4 is in internal testing. None of the text below
has been entered or submitted.

## Order

1. Done: the App Store Connect record, for the bundle id `com.mlynn.latch.remote`. Its
   name is App Latch Remote, because Latch Remote was taken. On the iPhone the app is
   still called Latch Remote.
2. `sh Scripts/make-testflight-remote.sh --upload`
3. Done: the Internal group, with one tester and automatic distribution off. Build 4
   kept the pairing of the Ad Hoc copy, and Lock All worked on 2026-12-01.
4. Before external testers: a public download of the Mac app, and the privacy policy
   at a public address. The repository is private, so neither is public now.
5. Build 3 failed processing (error 90626): an App Intent description cannot contain
   "mac". Uploading succeeds first, so check the status in TestFlight afterwards.
6. Raise `CURRENT_PROJECT_VERSION` before each upload. Builds expire after 90 days.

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

## Beta: what to test

Pair with Latch on your Mac, then: unlock by scanning; Lock All Apps; Lock One App;
the buttons on an alert; Siri and Shortcuts. Try Wi-Fi and cellular. For locking and
alerts, sign in to the same iCloud account on both devices. Tell us what the
screen said and the time if it does not lock.

## Review notes

Latch Remote needs the Mac app. It is notarized: TODO public download link.
Video of pairing, unlocking and locking: TODO.

1. On a Mac, open Latch, set a PIN and add an app, such as Calculator.
2. Settings > Add iPhone, enter the PIN, and scan the code in Latch Remote.
   Allow the camera and the local network. Both devices on one network.
3. Open Calculator on the Mac, choose Use iPhone, and scan to unlock it.
4. To lock from the phone: turn on "Allow locking from iPhone" on the Mac, sign in to
   the same iCloud account on both, then tap Lock All Apps.

No account is needed in the app. It never controls a Mac that has not been paired by
scanning a code on its screen after entering its PIN.
