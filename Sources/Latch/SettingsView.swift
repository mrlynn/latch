import AppKit
import AVFoundation
import ApplicationServices
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var locker: Locker
    let openLog: () -> Void

    @State private var retention = LogRetention.load()

    @State private var currentPIN = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var message = ""
    @State private var touchIDEnabled = UserDefaults.standard.bool(forKey: "touchIDEnabled")
    @State private var requirePINToQuit = UserDefaults.standard.bool(forKey: "requirePINToQuit")
    @State private var coverScreen = UserDefaults.standard.bool(forKey: ScreenCover.enabledKey)
    @State private var alertMode = AlertMode.load()
    @State private var alertPhotos = UserDefaults.standard.bool(forKey: AlertSender.photosKey)
    @State private var photoMode = PhotoMode.load()
    @State private var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var restartIfKilled = RestartGuard.isWanted
    @State private var restartNeedsApproval = RestartGuard.needsApproval
    @State private var restartUnwatched = RestartGuard.isUnwatched
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var accessibilityTrusted = AXIsProcessTrusted()

    var body: some View {
        ScrollView {
            content
        }
        .frame(width: 460, height: 580)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Both can change in System Settings while this window is open.
            accessibilityTrusted = AXIsProcessTrusted()
            restartNeedsApproval = RestartGuard.needsApproval
            restartUnwatched = RestartGuard.isUnwatched
            cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Latch").font(.largeTitle).bold()

            GroupBox("PIN") {
                VStack(alignment: .leading, spacing: 8) {
                    if PINStore.hasPIN() {
                        SecureField("Current PIN", text: $currentPIN)
                        SecureField("New PIN", text: $newPIN)
                        SecureField("Confirm new PIN", text: $confirmPIN)
                        Button("Change PIN", action: changePIN)
                    } else {
                        SecureField("New PIN (4 or more digits)", text: $newPIN)
                        SecureField("Confirm PIN", text: $confirmPIN)
                        Button("Set PIN", action: setPIN)
                    }
                    if !message.isEmpty {
                        Text(message).foregroundColor(.red).font(.caption)
                    }
                }
                .padding(4)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("Ask again", selection: $locker.relockPolicy) {
                    ForEach(RelockPolicy.choices, id: \.self) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .fixedSize()
                Text(relockExplanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Unlock with Touch ID", isOn: $touchIDEnabled)
                .onChange(of: touchIDEnabled) { value in
                    UserDefaults.standard.set(value, forKey: "touchIDEnabled")
                    ActivityLog.setting("Unlock with Touch ID", to: value)
                }
            Toggle("Cover the screen while locked", isOn: $coverScreen)
                .onChange(of: coverScreen) { value in
                    UserDefaults.standard.set(value, forKey: ScreenCover.enabledKey)
                    ActivityLog.setting("Cover the screen while locked", to: value)
                }
            Toggle("Require PIN to quit Latch", isOn: $requirePINToQuit)
                .onChange(of: requirePINToQuit) { value in
                    UserDefaults.standard.set(value, forKey: "requirePINToQuit")
                    ActivityLog.setting("Require PIN to quit", to: value)
                }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Take a photo", selection: $photoMode) {
                    ForEach(PhotoMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .fixedSize()
                .onChange(of: photoMode) { mode in
                    ActivityLog.setting("Take a photo", from: PhotoMode.load().title, to: mode.title)
                    mode.save()
                    IntruderCamera.requestAccessIfNeeded {
                        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
                    }
                }
                if photoMode != .off {
                    Text(photoExplanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if FileManager.default.fileExists(atPath: IntruderPhotos.directory.path) {
                        Button("Show Photos") { NSWorkspace.shared.open(IntruderPhotos.directory) }
                    }
                    if IntruderCamera.isSupported, cameraStatus == .denied {
                        Button("Open Camera Settings", action: openCameraSettings)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Picker("Alert my iPhone", selection: $alertMode) {
                    ForEach(AlertMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .fixedSize()
                .disabled(!AlertSender.isSupported)
                .onChange(of: alertMode) { mode in
                    ActivityLog.setting("Alert my iPhone", from: AlertMode.load().title, to: mode.title)
                    mode.save()
                    AlertSender.shared.settingsChanged()
                }
                if alertMode != .off {
                    Toggle("Include the photo, if one is taken", isOn: $alertPhotos)
                        .onChange(of: alertPhotos) { value in
                            UserDefaults.standard.set(value, forKey: AlertSender.photosKey)
                            ActivityLog.setting("Include photos in alerts", to: value)
                        }
                }
                Text(alertExplanation)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Restart Latch if it is killed", isOn: $restartIfKilled)
                    .disabled(!RestartGuard.isSupported)
                    .onChange(of: restartIfKilled) { value in
                        toggleRestart(value)
                    }
                Text(restartExplanation)
                    .font(.caption)
                    .foregroundColor(restartUnwatched ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if restartNeedsApproval {
                    Button("Open Login Items Settings", action: RestartGuard.openLoginItemsSettings)
                }
            }
            Toggle("Open at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { value in
                    toggleLogin(value)
                }

            if !accessibilityTrusted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Latch works best with Accessibility access, so it can hide locked apps reliably.")
                        .font(.caption)
                    Button("Open Accessibility Settings", action: openAccessibilitySettings)
                }
            }

            PhoneSettingsView()

            GroupBox("Locked apps") {
                VStack(alignment: .leading, spacing: 8) {
                    if locker.protectedApps.isEmpty {
                        Text("No apps locked yet. Add one below.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(locker.protectedApps) { app in
                            HStack {
                                Image(nsImage: app.icon)
                                    .resizable()
                                    .frame(width: 20, height: 20)
                                Text(app.name)
                                Spacer()
                                Button("Remove") {
                                    locker.removeApp(bundleIdentifier: app.bundleIdentifier)
                                }
                            }
                        }
                    }
                    Button("Add App…", action: addApp)
                }
                .padding(4)
            }

            GroupBox("Activity log") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Keep entries for", selection: $retention) {
                        ForEach(LogRetention.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    .onChange(of: retention) { value in
                        let old = LogRetention.load()
                        // Shortening it deletes evidence, so it needs the PIN.
                        let isShorter = value != .forever && (old == .forever || value.rawValue < old.rawValue)
                        if isShorter, PINStore.hasPIN(), !PINPrompt.confirm(
                            title: "Delete older entries?",
                            info: "Entries older than \(value.title) will be deleted. Enter your PIN.",
                            button: "Delete", context: "activity-log"
                        ) {
                            retention = old
                            return
                        }
                        guard value != old else { return }
                        ActivityLog.setting("Keep log entries for", from: old.title, to: value.title)
                        value.save()
                        ActivityLog.shared.prune()
                    }
                    Button("Open Activity Log…", action: openLog)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            Text("Latch is a deterrent, not security. Anyone who can quit Latch or kill it in Activity Monitor bypasses it. Keep FileVault on and your account password strong.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(20)
    }

    private var relockExplanation: String {
        switch locker.relockPolicy {
        case .session:
            return "An unlocked app stays unlocked until it quits, or the Mac locks, sleeps or starts the screen saver."
        case .afterMinutes:
            return "The time starts when you switch away from the app. It also locks when it quits, or the Mac locks, sleeps or starts the screen saver."
        case .everyTime:
            return "An app locks again each time you switch back to it."
        }
    }

    private var photoExplanation: String {
        guard IntruderCamera.isSupported else {
            return "Not available in this build: the camera needs Latch to run as Latch.app."
        }
        switch cameraStatus {
        case .denied, .restricted:
            return "Latch does not have camera access, so no photos are taken."
        default:
            let note = "Saved in ~/.latch/photos. The camera's indicator light still comes on."
            return photoMode == .everyAccess ? note + " This includes you, and photos are kept until you delete them." : note
        }
    }

    private var alertExplanation: String {
        if !AlertSender.isSupported {
            return "Not available in this build: it needs Latch to be signed for iCloud."
        }
        if alertMode == .off {
            return "Alerts go through your own iCloud, so they reach your iPhone anywhere."
        }
        if let problem = AlertSender.shared.problem {
            return "The last alert could not be sent and will be retried: \(problem)"
        }
        let note = "Turn on alerts in Latch Remote too, on an iPhone with the same iCloud account."
        return alertMode == .everyAccess ? note + " Includes when you open an app yourself." : note
    }

    private var restartExplanation: String {
        if !RestartGuard.isSupported {
            return "Not available in this build: it needs Latch to run as Latch.app."
        }
        if restartNeedsApproval {
            return "Waiting for you to allow Latch in the background in System Settings, then reopen Latch."
        }
        if restartUnwatched {
            return "Not working: macOS is not running this copy of Latch, so it would not come back. If this lasts more than a minute, turn it off and on again."
        }
        return "Also opens Latch at login. Quitting from the menu still works. Changing this restarts Latch and locks your apps."
    }

    private func toggleRestart(_ enabled: Bool) {
        // Also called when the toggle is set back after a failure.
        guard enabled != RestartGuard.isWanted else { return }
        ActivityLog.setting("Restart Latch if it is killed", to: enabled)
        // Not inside SwiftUI's update: this may wait for another copy.
        DispatchQueue.main.async {
            if enabled {
                do {
                    try RestartGuard.enable()
                } catch {
                    ActivityLog.setting("Restart Latch if it is killed", to: false)
                    message = "Could not turn on restarting: \(error.localizedDescription)"
                }
            } else {
                RestartGuard.disable()
            }
            restartIfKilled = RestartGuard.isWanted
            restartNeedsApproval = RestartGuard.needsApproval
            restartUnwatched = RestartGuard.isUnwatched
        }
    }

    private func setPIN() {
        guard newPIN.count >= 4 else {
            message = "PIN needs at least 4 digits."
            return
        }
        guard newPIN == confirmPIN else {
            message = "PINs do not match."
            return
        }
        if PINStore.setPIN(newPIN) {
            ActivityLog.record(.pinSet)
            message = ""
            newPIN = ""
            confirmPIN = ""
        } else {
            message = "Could not save the PIN. Check Keychain access."
        }
    }

    private func changePIN() {
        guard !currentPIN.isEmpty else {
            message = "Enter your current PIN."
            return
        }
        switch PINGate.shared.check(currentPIN, context: "latch-settings") {
        case .correct: break
        case .wrong:
            message = "Current PIN is wrong."
            return
        case .lockedOut:
            message = "Too many attempts. Try again in 30 seconds."
            return
        }
        guard newPIN.count >= 4 else {
            message = "PIN needs at least 4 digits."
            return
        }
        guard newPIN == confirmPIN else {
            message = "PINs do not match."
            return
        }
        if PINStore.setPIN(newPIN) {
            ActivityLog.record(.pinChanged)
            message = ""
            currentPIN = ""
            newPIN = ""
            confirmPIN = ""
        } else {
            message = "Could not save the PIN. Check Keychain access."
        }
    }

    private func toggleLogin(_ enabled: Bool) {
        // Also called when the toggle is set to match the system; do nothing then.
        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            ActivityLog.setting("Open at login", to: enabled)
        } catch {
            message = "Could not change the login item: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let id = Bundle(url: url)?.bundleIdentifier {
                    locker.addApp(bundleIdentifier: id)
                }
            }
        }
    }

    private func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
