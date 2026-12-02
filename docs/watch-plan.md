# Apple Watch: plan

Lock apps on the Mac from the wrist, and see which are open. Status: phase 0 half
done (the watch can make and use a lock key); phase 1 built and seen working on a watch; phase 2 built, and a watch added on
devices; phase 3 built, and Lock All from the watch worked once.

## What it does

- **Lock All** from the watch app, a complication, or the alert's button.
- **Lock one app** from the Mac's list of protected apps, shown "as of" a time, with the
  exposed ones first.
- **Locked at** only after the Mac signs a reply, as on the phone. Until then "Sent,
  waiting for Mac".
- **Alerts** on the wrist, with Lock This App and Lock All Apps.

Not included:

- **Unlocking.** It needs a code scanned from the Mac's screen, and the watch has no
  camera. The PIN, Touch ID and the iPhone stay the ways to unlock.
- **Pairing on the watch alone.** The watch is added through the iPhone (below).
- **Siri on the watch**, at first. See Decisions.

## How the watch proves it is you

| Option | Verdict |
| --- | --- |
| **Its own lock-only key** | **Chosen.** Locks from the watch's own Wi-Fi or cellular, with the phone off or away. |
| Relay through the iPhone | No Mac change, but works only with the phone nearby and reachable, which is when the phone would do. |
| Copy the phone's lock key | Impossible: Secure Enclave keys cannot leave the phone. A key that could would be weaker. |

The watch makes a P-256 key in its Secure Enclave, usable without a passcode prompt
while the watch is unlocked on the wrist (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`,
`.privateKeyUsage`, as `PhoneKey.createLockKey`). The watchOS SDK has `SecureEnclave`
from watchOS 6, and an Apple Watch Ultra made and used one (phase 0). Older watches are
not tested.

The Mac learns the key the way it learns the phone's: during pairing, inside the
request the phone authenticates with the one-time secret from the Mac's screen. So
adding a watch needs the Mac's PIN, as adding a phone does, and nothing on the network
can slip in a key.

## Security

1. **Lock-only device.** The Mac stores the watch as its own device: its own ID, name
   and lock key, and no unlock key. `UnlockOffer.accepts` must never match it. A test
   proves a watch key cannot approve an unlock.
2. **Own sequence.** `RemoteHistory` already keeps the highest sequence per device ID,
   so the watch's commands are numbered apart from the phone's and neither can stall
   the other. The watch saves its next number before sending, as the phone does.
3. **Same commands.** `latch-remote-lock-v1` and the reply are unchanged. The Mac does
   not need to know a command came from a watch, only which device signed it.
4. **Removing.** Settings lists the watch under its phone, marked "lock only", with its
   own Remove. Removing the phone removes its watches too. Unpairing the watch from
   the phone, or erasing it, leaves an unusable key on the Mac until removed: shown,
   not silently kept.
5. **What the watch holds.** Each Mac's ID, name and public key, its own device ID, and
   its key blob, in the watch's Keychain. Nothing secret crosses from the phone.
6. **Loss.** Someone wearing your unlocked watch can lock your Mac, never unlock it.
   Taking the watch off locks it, which stops its key working.

## Pairing

New pairing version 3. `PairingOffer.version` goes to 3. `PairRequest` gets an optional
list of extra lock-only devices: `[LockDevice(id, name, lockKey)]`, under a v3
transcript. Without it the v1 and v2 transcripts are unchanged.

1. The phone asks the watch for a key over WatchConnectivity (`sendMessage`, watch app
   open). The watch makes it, keeps the blob, and answers with its ID, name and public
   key.
2. The phone sends the usual pairing request, with the watch inside it.
3. The Mac adds the phone and the watch. Its reply's HMAC covers both IDs, so the phone
   knows both were accepted.
4. The phone sends the watch the Mac's ID, name and public key, and "paired".

Adding a watch to a phone already paired: Settings > Add iPhone shows a code as now; the
phone sees it already knows this Mac and offers **Add Apple Watch**, which sends a v3
request with the existing phone ID and the watch. The Mac accepts that only for a phone
it has, from a request authenticated with the fresh secret.

`PhoneConnection` and `PhoneServer` carry the request unchanged. Older Macs offer
version 2 or none, so the phone hides Add Apple Watch for them.

## The watch app

- A SwiftUI watchOS app, embedded in Latch Remote (`com.mlynn.latch.remote.watchkitapp`),
  with the same iCloud container. watchOS 10 or later.
- **Mac list** → Mac screen: Lock All Apps, then the protected apps with Lock buttons,
  "as of" the status time. One Mac skips the list.
- Shares `Sources/Latch/Shared` (`RemoteCommand`, `PhoneProtocol`, `LatchAlert`) and the
  lock flow: send, poll for the reply, time out without calling it a failure. Pull
  `RemoteLockModel`'s sending and waiting into a shared file rather than copy it.
- Talks to iCloud itself. Polls only while on screen: a reply within about 20 seconds
  is expected, as on the phone. After that, "Sent, not answered yet".
- **Complication** (WidgetKit, accessory circular and corner): a lock icon that opens
  the Mac screen. It shows no app names: the watch face is seen by others.
- Haptic on Locked, and on Rejected.

## Alerts on the watch

Without a watch app, the phone's alerts already show on the watch. Whether their
buttons work from there, and which app runs them, is phase 0's second check. With the
watch app installed, the watch app may receive the actions itself; then it locks with
its own key, looking the alert up in iCloud for the Mac and app IDs as the phone does.

## Phases

Each phase ships alone.

### 0. Checks on devices (no code)

- **Done, passed.** The key, with `Probes/WatchKeyProbe`, a watch-only app apart from
  Latch Remote. On 2026-12-02, on an Apple Watch Ultra (first generation, watchOS
  26.6.1), installed with `devicectl` and run with its output read back:

  | Check | Result |
  | --- | --- |
  | `SecureEnclave.isAvailable` | Yes |
  | Make a lock key, settings as the phone's | Passed, 43 ms |
  | Sign a lock transcript, verify it | Passed, 19 ms |
  | Save the key blob in the Keychain, read it back | Passed |
  | Sign again with the stored blob, same public key | Passed |

  Not tried: an older watch (watchOS 10 runs back to Series 4), and using the key
  with the watch off the wrist, which should fail.

- **Not done.** Tap Lock This App on an alert on the watch, with the phone in a pocket
  and with it away. Record whether the Mac locked, from its log.

Installing needed the watch awake, unlocked and on the Mac's Wi-Fi, and a build for that
watch (`-allowProvisioningDeviceRegistration`) so its profile lists it.

### 1. Watch app, read-only

Mac list and status from iCloud, verified against the Mac's key. Macs arrive from the
phone over WatchConnectivity (`updateApplicationContext`). Proves the target,
signing, iCloud and the shared code, with no new trust.

Built on 2026-12-02 (`Sources/LatchWatch`, `Sources/LatchRemote/WatchSync.swift`,
`Sources/Latch/Shared/WatchLink.swift`):

- The phone sends each Mac's ID, name and public key with `updateApplicationContext`
  whenever its list changes. The watch keeps them in `UserDefaults`.
- The watch reads `status-<macID>` from the `Remote` zone every 15 seconds while a Mac
  is on screen, shows it only if `RemoteStatus.replaces` accepts it (signed by that
  Mac, not older), open apps first. The phone uses the same check now.
- The watch app is embedded in Latch Remote, bundle id
  `com.mlynn.latch.remote.watchkitapp`, with the same iCloud container. Both share one
  version from `project.yml`'s `remoteVersion` group, as App Store Connect requires.
- Tests: `WatchLinkTests`, five. Four deliberate breaks each failed a test.

On devices, 2026-12-02 at 09:05: the Ad Hoc build (production iCloud) on the iPhone,
its watch app installed on the Apple Watch Ultra with `devicectl`. With Latch Remote
opened once on the phone, the watch showed Michael's Mac mini, "1 open": Messages open,
Signal locked. On the Mac, Messages was running and visible and Signal was not running.
Screenshots were taken with `devicectl device capture screenshot`; it returns black
while the watch screen is off.

Not tried: two Macs, a Mac with remote lock off, the watch away from the phone, a
change seen within the 15 seconds, and the TestFlight build.

### 2. Watch key and pairing v3

Mac: lock-only devices in `PhoneStore`, pairing v3, Settings rows. Phone: Add Apple
Watch. Watch: key, Keychain, sequence. Latch 0.3.

Built on 2026-12-02, differently from the pairing section above: a separate message
rather than a field in `PairRequest`, so pairing a phone is unchanged.

- `PairingOffer.version` is 3 (`takesWatch`). A phone already paired with the Mac, with
  a lock key, scanning a new code offers "Add your Apple Watch" instead of adding itself
  again. To add the phone again, remove the Mac on the phone first.
- After Face ID, the phone asks the watch (`sendMessage`, watch app open) for a key.
  The watch makes it, keeps the blob in its Keychain by Mac ID, and answers with a
  `LockDevice`: a new ID, its name and the public key.
- `PhoneMessage.addWatch(AddWatchRequest)`, tagged with the code's secret over
  `latch-pair-watch-v1` (Mac ID and key, phone ID, watch ID, name and key). The Mac
  accepts it only for a phone it has with a lock key, and only for a key that is not
  one of that phone's and an ID that is not a phone's. It replies over
  `latch-pair-watch-reply-v1` (Mac, phone and watch IDs).
- The Mac keeps `PairedWatch` in the Keychain item `watches`, one for each phone; a
  new one replaces the last. `PhoneStore.lockSigners` gives the phones with lock keys
  and the watches whose phone is still paired, for checking commands; the watch's
  entry has an empty unlock key, which `UnlockOffer.accepts` skips and could not verify
  anyway. Removing a phone removes its watches. Settings lists each under its phone,
  "lock only", with Remove, and any whose phone is gone as "not in use". Log events
  `watchPaired` and `watchRemoved`.
- The phone saves the watch's ID with the Mac and passes it on in `WatchMac.watchID`;
  the watch shows "This watch can lock" when it matches the key it holds.
- Tests: `WatchPairingTests`, ten. Six deliberate breaks of the checks each failed a
  test; removing the empty-key skip in `UnlockOffer.accepts` failed none, as the empty
  key never verifies.

Known: the watch replaces its key for a Mac before the Mac answers, so a refused or
failed add leaves the watch unable to lock that Mac until added again.

On devices, 2026-12-02: a Developer ID build of Latch, not notarized, in place of 0.2.1
(kept as `Release/Latch-0.2.1-installed.app`), and the Ad Hoc phone and watch apps.
Reported added; the Mac saved its `watches` Keychain item at 09:52:21. The watch's
"can lock" line was not seen: its screen was off for each screenshot.

### 3. Locking from the watch

Lock All and one app, replies, haptics, the complication.

Built on 2026-12-02:

- `RemoteLockModel` is shared by Latch Remote and the watch app. It takes how to sign
  a command and how to find a Mac (`LockableMac`, which `PairedMac` and `WatchMac`
  are). The phone's behaviour is unchanged.
- The watch signs with `WatchLockCommands`: its key for that Mac, its ID there as the
  sender, and its own sequence, saved before sending. It saves to iCloud itself.
- On the Mac's screen, once the Mac has the watch: Lock All, and each open app as a
  button. The same states as the phone, then "Locked at". A success or failure haptic,
  and the list refreshed after a lock.
- A WidgetKit complication (`Sources/LatchComplication`,
  `com.mlynn.latch.remote.watchkitapp.widget`; Apple refused `.complication`): a lock in
  the circular, corner and inline families, opening the app. No names on it.

On devices, 2026-12-02: the Ad Hoc build, the Mac on the phase 2 test build. Lock All
on the watch was reported as "Locked at"; the Mac's `remote-history` Keychain item
changed at 10:13:30, its first change since 04:24:43. Afterwards Messages was running
and visible on the Mac, which may be the lock prompt in front of it; not checked.

Not tried: locking one app from the watch, the complication on a face, the watch on
cellular or away from the phone, the haptics, and a Mac with the watch removed.

### 4. Alerts

Buttons on the watch, by whichever path phase 0 found.

## Tests

Unit, with `swift test`:

- v3 request: accepted; watch key altered, added or dropped after tagging is refused;
  same key as the phone's refused; v1 and v2 unchanged.
- a lock-only device never approves an unlock; its commands lock.
- phone and watch sequences are independent; a stale watch command is refused while
  the phone's still run.
- removing the phone removes its watch; removing the watch leaves the phone.
- stored devices from 0.2 still decode.

On devices: watch on Wi-Fi with the phone off; on cellular; watch locked (taken off);
Mac asleep, offline then back; two Macs; an alert button with the phone away.

## Release

1. Mac 0.3 and the phone build with the watch app go out together. The watch's Lock is
   hidden for a Mac below 0.3.
2. Check the existing record types in production cover it. Nothing new is planned in
   iCloud; if that changes, deploy before any build (see `remote-lock-plan.md`).
3. New TestFlight build, so another Beta App Review. The watch app needs its own
   icons and privacy manifest.
4. Update the site: help article, FAQ, privacy page (the watch holds Mac IDs and
   names).

## Decisions

| Question | Recommendation |
| --- | --- |
| Passcode or wrist detection to lock? | Wrist detection only. Locking is safe and should be fast. |
| Siri on the watch? | Later. Needs the App Intent in the watch app too; test after phase 3. |
| A Control (Control Center, Action button)? | Later. A control lives in an extension, which needs a shared Keychain group for the key. |
| Unlock from the watch near the Mac? | No. A new proximity protocol, and weaker than scanning. |
| Watch without an iPhone? | No. The phone pairs it and passes it Macs. |
