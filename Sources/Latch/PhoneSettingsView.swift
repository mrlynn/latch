import SwiftUI

/// The iPhone section of Settings.
struct PhoneSettingsView: View {
    @State private var phones = PhoneStore.phones()
    @State private var watches = PhoneStore.watches()
    @State private var isPairing = false
    @State private var message = ""
    @State private var allowsLocking = RemoteCommandReceiver.isEnabled

    var body: some View {
        GroupBox("iPhone") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(phones) { phone in
                    HStack {
                        Image(systemName: "iphone")
                        Text(phone.name)
                        Spacer()
                        Button("Remove") {
                            if PhoneStore.remove(id: phone.id) {
                                ActivityLog.record(.phoneRemoved, subject: phone.id, name: phone.name)
                            } else {
                                message = "Could not change the Keychain."
                            }
                            reload()
                        }
                    }
                    ForEach(watches.filter { $0.phoneID == phone.id }) { watchRow($0, note: "lock only") }
                }
                // Its iPhone was removed or added again, so it no longer locks.
                ForEach(watches.filter { watch in !phones.contains { $0.id == watch.phoneID } }) {
                    watchRow($0, note: "not in use: its iPhone was removed")
                }
                Text(explanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text(message).foregroundColor(.red).font(.caption)
                }
                Toggle("Allow locking from iPhone", isOn: Binding(
                    get: { allowsLocking },
                    // Not inside SwiftUI's update: this asks for the PIN.
                    set: { value in DispatchQueue.main.async { setAllowsLocking(value) } }
                ))
                .disabled(!RemoteCommandReceiver.isSupported)
                Text(lockExplanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Add iPhone…", action: addPhone)
                    .disabled(!PhoneStore.isSupported)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
        .sheet(isPresented: $isPairing) {
            PairingView { result in
                isPairing = false
                message = result ?? ""
                reload()
                RemoteCommandReceiver.shared.settingsChanged()
            }
        }
    }

    private func watchRow(_ watch: PairedWatch, note: String) -> some View {
        HStack {
            Image(systemName: "applewatch")
            Text(watch.name)
            Text(note).font(.caption).foregroundColor(.secondary)
            Spacer()
            Button("Remove") {
                if PhoneStore.removeWatch(id: watch.id) {
                    ActivityLog.record(.watchRemoved, subject: watch.id, name: watch.name)
                } else {
                    message = "Could not change the Keychain."
                }
                reload()
            }
        }
        .padding(.leading, 20)
    }

    private func reload() {
        phones = PhoneStore.phones()
        watches = PhoneStore.watches()
    }

    private var lockExplanation: String {
        if !RemoteCommandReceiver.isSupported {
            return "Locking from iPhone is not available in this build: it needs Latch to be signed for iCloud."
        }
        if allowsLocking, !phones.contains(where: { $0.lockKey != nil }) {
            return "Add your iPhone again to lock from it. It was added before Latch could do this."
        }
        if allowsLocking, let problem = RemoteCommandReceiver.shared.problems.text {
            return problem
        }
        return "Lock all your apps from Latch Remote, on any network. Goes through your own iCloud, so both devices need the same account. It cannot unlock. To add an Apple Watch, choose Add iPhone and scan the code with the iPhone already added."
    }

    private func setAllowsLocking(_ allowed: Bool) {
        guard allowed != allowsLocking, !PINStore.hasPIN() || PINPrompt.confirm(
            title: allowed ? "Allow locking from iPhone?" : "Stop locking from iPhone?",
            info: "Enter your PIN.", button: allowed ? "Allow" : "Stop", context: "remote-lock"
        ) else { return }
        UserDefaults.standard.set(allowed, forKey: RemoteCommandReceiver.enabledKey)
        ActivityLog.setting("Allow locking from iPhone", to: allowed)
        allowsLocking = allowed
        RemoteCommandReceiver.shared.settingsChanged()
    }

    private var explanation: String {
        PhoneStore.isSupported
            ? "Unlock by scanning a code with the Latch Remote app and using Face ID. Both devices must be on the same network, or close together."
            : "Not available in this build: it needs Latch to run as Latch.app."
    }

    private func addPhone() {
        message = ""
        guard PINStore.hasPIN() else {
            message = "Set a PIN first."
            return
        }
        // Whoever adds a phone can unlock everything with it.
        guard PINPrompt.confirm(
            title: "Add an iPhone?", info: "Enter your PIN. An added iPhone can unlock every locked app.",
            button: "Continue", context: "add-iphone"
        ) else { return }
        ActivityLog.record(.phonePairingStarted)
        isPairing = true
    }
}

private struct PairingView: View {
    /// Called once with nil for success or cancel, or what went wrong.
    let done: (String?) -> Void

    @State private var pairing = PhoneUnlock()
    @State private var code: NSImage?

    var body: some View {
        VStack(spacing: 16) {
            Text("Scan with Latch Remote").font(.headline)
            if let code {
                Image(nsImage: code)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 260, height: 260)
                    .background(Color.white)
                    .accessibilityLabel("QR code to add your iPhone")
            }
            Text("Do not let anyone else scan this code. It works once, for 2 minutes.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel") {
                ActivityLog.record(.phonePairingEnded, ["result": "cancelled"])
                finish(nil)
            }
                .keyboardShortcut(.cancelAction)
        }
        .padding(20)
        .frame(width: 320)
        .onAppear {
            code = pairing.beginPairing(
                onPaired: { finish(nil) },
                onFailure: { failure in finish(failure == .expired ? "The code expired." : "Latch cannot use the local network. Check Privacy & Security > Local Network.") }
            )
            if code == nil { finish("Could not read the Keychain.") }
        }
        .onDisappear { pairing.cancel() }
        // Settings closes; the code must stop working even if this view lingers.
        .onReceive(NotificationCenter.default.publisher(for: Locker.userLeft)) { _ in
            ActivityLog.record(.phonePairingEnded, ["result": "user left"])
            finish(nil)
        }
    }

    private func finish(_ message: String?) {
        pairing.cancel()
        if let message { ActivityLog.record(.phonePairingEnded, ["result": message]) }
        done(message)
    }
}
