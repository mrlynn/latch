# Remote lock: plan

Lock apps on the Mac from Latch Remote, from any network. Status: proposed,
nothing built.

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

**Polling is required.** Apple treats push as best effort, and developers report
silent CloudKit pushes arriving late or not at all on macOS. Push is the fast
path; polling sets the expected delay:

- every 15 seconds while any app is unlocked
- every 5 minutes otherwise, when nothing is exposed
- at once on a push, wake, screen unlock, launch or network return

Target, to be measured: under 5 seconds with push, under 20 without it, with the
Mac awake and online. Hold a `ProcessInfo` activity while polling fast, so App
Nap does not stretch it, and allow idle system sleep.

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
   server `creationDate`, so clock differences do not matter.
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

### 0. Protect Settings (small)

`AppDelegate.openSettings`: `PINPrompt.confirm` when `PINStore.hasPIN()`, with
context `settings`, added to `SecurityEvents.name(for:)`. First run still opens
without one. Done when every control listed above is out of reach without the PIN.

### 1. Spike: command round trip (small, decides timing)

Add `com.apple.developer.aps-environment` to `LatchCloud.entitlements`. Apple
lists both Push Notifications and CloudKit as available to Developer ID. On real
devices, with development and Developer ID builds, measure push and poll delay
over cellular. Also check:

- whether the Mac receives its own alert subscription's pushes after registering
- whether App Nap delays the poll
- how CloudKit behaves while the screen is locked

Gate: if polling cannot stay under 20 seconds, revisit the transport.

### 2. Lock All, end to end (medium)

- `Shared/RemoteCommand.swift`: command, reply, transcripts, verification. Pure
  and testable.
- `Shared/PhoneProtocol.swift`: optional `lockKey` in `PairRequest` and
  `PairedPhone`. A request that has one uses a v2 transcript; without one the v1
  transcript is unchanged, so existing pairings still unlock.
- `RemoteCommandReceiver.swift`: subscription, polling, change token, replay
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

### 3. Lock one app (medium)

The Mac publishes a signed list of protected apps and their lock state when it
changes, debounced. The phone shows it "as of" a time, since it may be stale. Add
`Locker.lock(bundleIdentifier:)`, ending sessions for every process of that app.
An app outside the protected list is rejected.

### 4. Convenience (optional)

Lock from an alert notification ("Excel was opened on ..."), a Home Screen or
Control Center button, Siri. The alert action is the most useful.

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
2. Deploy the new record types to production in CloudKit Console before any
   Developer ID or Ad Hoc build.
3. Ship Mac and phone together. Remote lock is hidden if either is older.
4. Update README: iCloud setup, what is stored, the limits below.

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
