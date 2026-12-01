# Remote lock: plan

Lock apps on the Mac from Latch Remote, from any network. Status: phases
0 to 4 built, 4 partly tried on devices. Lock All worked between an iPhone and a Mac on 2026-12-01, with
development builds and then with 0.2.0 on production iCloud.

## What it does

- **Lock All** on the phone ends every unlock session and hides every protected app.
- **Lock one app** does the same for one app from the Mac's protected list.
- The phone shows **Locked** only after the Mac signs a reply. Until then it
  shows "Sent, waiting for Mac".

Not included:

- **Remote unlock.** Scanning a code at the Mac stays the only phone unlock.
- **Adding or removing protected apps remotely.**
- **Overriding the PIN.** The PIN and Touch ID still unlock at the Mac.

## Transport: the user's private iCloud database

| Option | Verdict |
| --- | --- |
| **CloudKit private database** | **Chosen.** Alerts already use it, it crosses networks, and neither device accepts incoming connections. |
| Our own relay and push service | Faster and measurable, but needs hosting and breaks "no server of ours". |
| VPN or port forwarding to the Mac | User setup, and the Mac would have to listen all the time. |

The phone saves a signed command. The Mac fetches, verifies and runs it, then
saves a signed reply. Both devices need internet and the same iCloud account.

**Polling only.** In testing, push registered but none arrived in 40 iPhone pings,
so push is left out. The Mac checks:

- every 5 seconds while any app is unlocked or visible
- every 5 minutes otherwise, when nothing is exposed
- at once on wake, screen unlock, launch or network return

Measured with a 15-second poll, development iCloud, Mac awake on AC power:

| Run | Answered | Median | Worst |
| --- | --- | --- | --- |
| Mac to itself, App Nap protection on | 20 of 20 | 5.3 s | 13.5 s |
| Mac to itself, protection off | 20 of 20 | 6.5 s | 14.9 s |
| iPhone, first session (network not confirmed) | 20 of 20 | 8.0 s | 15.3 s |
| iPhone on 5G, Mac unlocked | 10 of 10 | 5.8 s | 13.5 s |
| iPhone on 5G, Mac screen locked | 10 of 10 | 8.6 s | 15.1 s |

These are from iCloud accepting the ping to iCloud accepting the answer. On the
phone, including sending and reading the reply, 19 of the 20 pings on 5G took
20.0 seconds or less. The other took 51.9: the Mac answered in time but the
phone saw the reply late. So requests time out after 5 seconds and retry, and
no answer is never shown as a failure. The 5-second poll is not measured yet.

A `ProcessInfo` activity is held while polling fast, so App Nap does not stretch
it. It allows idle system sleep.

## Security

1. **Lock-only key.** Today's phone key can unlock, and needs Face ID each time.
   Pairing adds a second Secure Enclave key, usable without Face ID, that the
   Mac accepts only for lock commands. Someone holding the unlocked phone could
   lock the Mac but not open it. It also makes a widget or Siri possible later.
2. **Signed content.** Label `latch-remote-lock-v1` over Mac ID, phone ID,
   command ID, sequence number, issue time, action and app ID. Same
   `phoneTranscript` encoding as today.
3. **No replay.** The Mac keeps the highest sequence per phone in the Keychain
   and rejects anything at or below it. The phone saves its next number before
   sending. Work through commands in sequence order, not arrival order.
4. **Late commands still lock.** Cutting Wi-Fi should delay a lock, not cancel
   it, and a late lock costs one PIN entry. Expire after 24 hours by CloudKit's
   server `creationDate`, so clock differences do not matter. This is not replay
   protection: a copied command saved again gets a new date. Only the sequence
   in the Keychain stops that, so a failure to save it is logged and shown in
   Settings, and saving is tried again at each check.
5. **Signed replies.** The Mac signs `latch-remote-reply-v1` over the command
   ID, result and time. The phone checks it with the Mac key it already has.
6. **Opt in.** "Allow locking from iPhone" is off by default. Turning it on or
   off needs the PIN. Removing a phone stops its commands at once.
7. **App names** go in CloudKit `encryptedValues`. Alerts already send app names.

## Fix first: Settings is not protected

Settings opens without the PIN, and these take effect at once:

- **Remove** on a locked app, which also unhides it if its prompt is pending
  (`Locker.removeApp`)
- turning off "Require PIN to quit"
- loosening "Ask again"
- turning off alerts, the restart guard, or the screen cover
- removing the paired iPhone

Anyone at the Mac could undo a remote lock in two clicks. Require the PIN to open
Settings once a PIN exists, and close Settings when the user leaves the Mac or a
lock command arrives. `LogWindowController` already closes on leaving.

## Phases

Each phase ships alone.

### 0. Protect Settings (done)

`AppDelegate.openSettings`: `PINPrompt.confirm` when `PINStore.hasPIN()`, with
context `settings`, added to `SecurityEvents.name(for:)`. First run still opens
without one. Done when every control listed above is out of reach without the PIN.

### 1. Spike: command round trip (done)

Results under Transport. Not covered: push delivery (registered, never arrived,
cause unknown), battery, sleep, network loss and Developer ID.

### 2. Lock All, end to end (built, first device test passed)

Reported working on devices: Lock All, and tapping it again. The Mac handled
commands at three times on 2026-12-01: 07:30:29, 07:34:29 and 07:36:37.
Tap-to-locked times were not recorded. Its log shows the 5-second poll running.

Tested with a fake iCloud that fails on demand (`RemoteExchangeTests`): Mac offline
then back, network lost between locking and answering, restart, Keychain not
readable, records that fail to download, turned off mid-request, and two Macs. Four
of the checks were broken on purpose to see a test fail. Writing these found two ways a
command could be lost until Latch restarted, now fixed.

Tested live: a command for another Mac was left alone by a running Latch for 5.5
minutes while it polled.

Not tested on devices: a command arriving while the screen is locked, sleep and wake,
two real Macs (only one available), battery, cellular tap-to-locked times. Network loss passed (see phase 3), and Settings closing on a
command was reported working. The owner chose on 2026-12-01 to go on without the first.

- `Shared/RemoteCommand.swift`: command, reply, transcripts, verification. Pure
  and testable.
- `Shared/PhoneProtocol.swift`: optional `lockKey` in `PairRequest` and
  `PairedPhone`. A request that has one uses a v2 transcript; without one the v1
  transcript is unchanged, so existing pairings still unlock.
- `RemoteCommandReceiver.swift`: polling, change token, replay
  state, replies, deleting finished records.
- `Locker.swift`: return a result from the lock operation. The current
  `lockAllNow` does not check `isScreenLocked`; a remote one must not raise the
  prompt behind the login screen. With no PIN, reply "Set a PIN first" rather
  than Locked.
- Phone: `PhoneKeys.swift` gets the lock key, `RemoteLockModel.swift` sends and
  waits, `RemoteView.swift` gets Lock All per Mac.
- `LogEvent.swift`: `remoteLocked`, `remoteLockRejected`. Never rename existing
  raw values.
- Cloud: a separate `Remote` zone, so alert notifications are untouched.
- Existing phones must be added again to get a lock key. Phone IDs are new at
  each pairing, so the old entry has to be removed on the Mac.

Sent states on the phone: Sending, Waiting for Mac, Locked, Already locked,
Rejected, No answer yet ("It will lock when the Mac is back online").

### 3. Lock one app (built, reported working on devices)

The Mac saves a signed list of protected apps and whether each is exposed, when it
changes, at most every 15 seconds. The phone shows it "as of" a time, keeps the
newest, and checks it against the Mac's key. Turning remote lock off deletes it.

A `lockApp` command ends the sessions of every process of that app. An app outside
the protected list is answered "not protected". The phone sends commands to a Mac in
order, because an older one arriving late is refused. Lock All does not wait: it
replaces the single-app commands before it.

Reported working on devices on 2026-12-01, development builds. The Mac handled commands
at 09:24:42, 09:25:27, 09:25:31 and 09:27:46. Its recorder cannot tell a single-app
command from Lock All. It saw no network change, and no command during its one longer
screen lock (09:26:44 to 09:27:01), so those two were run again later.

Second run, reported working. The Mac was offline from 09:49:28 and a command was handled
at 09:52:49, as it reconnected: cutting the network delayed the lock and did not cancel
it. The activity log shows the result "locked", as read by the user, so an app was exposed
and the command locked it. The screen was also locked from 09:51:45 to 09:52:38, while
offline, so the app was open again before the command. Nothing was handled
while the screen was locked, so a command arriving then is still not shown.

### 4. Convenience (built, alert button confirmed on devices)

- Alerts have two buttons, Lock This App and Lock All Apps, which need the iPhone
  unlocked. The same buttons are on each alert in the app. An alert about Latch itself
  names no app, so Lock This App then locks all.
- Siri and Shortcuts have "Lock All Apps on Mac". A shortcut with it can go on the Home
  Screen, in Control Center or on the Action button. There is no widget of our own: that
  needs an extension with its own signing and shared Keychain access.
- A button waits 22 seconds for the Mac. With every app locked the Mac may take 5
  minutes, so the answer is then "sent, not answered yet".
- Alerts carry the Mac's ID and the app's bundle identifier only while locking from
  iPhone is on. Apple's push service sees both, and the app's name as before.
- Production iCloud refuses the new `macID` and `appID` fields until they are deployed.
  Both apps then fall back to alerts without buttons. The fallback is not tested.

Checked live in the development environment: the fields and the subscription are
accepted. Checked in the Simulator: the app launches.

On devices, 2026-12-01: alerts carried the IDs and the older subscription was replaced by
one with buttons. The first try reached no Mac; its cause was not established. The button
then also looked the alert up in iCloud if the push lacked its fields. After that, Lock
This App was reported as "Locked at", and the Mac handled commands at 11:00:54 and
11:01:08. Which control sent the second is not recorded. Not confirmed: Lock All from an
alert, the history buttons, Shortcuts, Siri, and a button with the iPhone locked.

## Tests

Unit tests, with `swift test`:

- valid, forged, altered, wrong-Mac and removed-phone commands
- replayed and out-of-order sequences, and the 24-hour limit
- a lock key cannot approve an unlock, and an unlock key cannot send a lock
- v1 pairings still decode and unlock
- no PIN, screen locked, app not running, app not protected, several processes

On devices: phone on cellular; Mac asleep; Mac offline then back; Latch killed;
Settings or a prompt open; two Macs; full-screen app; development and production.

## Release

1. Build and test in CloudKit's development environment.
2. Deploy the new record types, and the new `Alert` fields, to production in CloudKit
   Console before any Developer ID or Ad Hoc build. Delete test types first: nothing can
   be removed from production. Check production itself before publishing.
3. Ship Mac and phone together. Remote lock is hidden if either is older.
4. Update README: iCloud setup, what is stored, the limits below.

### 0.2.0

Published on 2026-12-01 before step 2 was done, so it could not lock until the schema was
deployed, just before 14:07. Latch kept failing to send the list of apps, every 15 to 19
seconds, and stopped after the deploy without a restart. Settings did not show it,
because each successful fetch cleared the error. Errors are now kept apart, and the list
is retried less often the longer it fails, up to every 5 minutes.

Then Lock All worked in production, on one try: the phone saved the command at 14:15:17,
the Mac ran it at 14:15:21, and the phone had the reply at 14:15:22, by iCloud's logs.
Not tried in production: one app, alert buttons, history buttons, Siri and Shortcuts.

Open: if the history exists but cannot be read, Latch still locks, and saving then
replaces it with only what this run has seen.

## Limits to state plainly

- An offline Mac cannot be locked until it is back. A sleeping Mac is already
  locked, because sleep ends every session.
- Someone who turns off the network, or quits or removes Latch, gets past it.
- Locking hides apps. It does not lock the Mac, log out or encrypt anything.
- The person at the Mac can still unlock with the PIN or Touch ID.

## Decisions

| Question | Recommendation |
| --- | --- |
| Face ID to lock? | No. Locking is safe and should be fast. |
| Run late commands? | Yes, for 24 hours. |
| Lock the whole Mac too? | Not now. It is a separate feature. |
| Lock when the Mac loses internet? | Not now. It closes the Wi-Fi gap but locks on every flaky connection. |
