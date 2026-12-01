import SwiftUI

/// The iPhone section of Settings.
struct PhoneSettingsView: View {
    @State private var phones = PhoneStore.phones()
    @State private var isPairing = false
    @State private var message = ""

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
                            phones = PhoneStore.phones()
                        }
                    }
                }
                Text(explanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text(message).foregroundColor(.red).font(.caption)
                }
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
                phones = PhoneStore.phones()
            }
        }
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
                onPaired: { _ in finish(nil) },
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
