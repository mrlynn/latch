import AppKit
import LocalAuthentication
import QuartzCore

/// A panel that takes keyboard input even when macOS declines to make Latch
/// the active app (activation is only a request since macOS 14).
private final class LockPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The prompt shown when a protected app comes to the front. It floats
/// above other apps (including full-screen ones) until the app is unlocked,
/// the app quits, or the user cancels or switches to something else.
///
/// Laid out to match the system's permission dialogs (NSAlert metrics). It is
/// not an NSAlert because that is modal and needs Latch to be the active app.
///
/// One controller lives as long as the Locker. PINGate keeps the failure count.
final class LockWindowController: NSWindowController {
    private weak var locker: Locker?
    private var app: NSRunningApplication?
    private var touchIDContext: LAContext?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let pinField = NSSecureTextField()
    private let unlockButton = NSButton(title: "Unlock", target: nil, action: nil)
    private let touchIDButton = NSButton(title: "Use Touch ID", target: nil, action: nil)
    private let phoneButton = NSButton(title: "Use iPhone", target: nil, action: nil)
    private let usePINButton = NSButton(title: "Use PIN", target: nil, action: nil)
    private let qrView = NSImageView()
    private let entry = NSStackView()
    private let phone = PhoneUnlock()
    private let cover = ScreenCover()
    private var isShowingCode = false
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let buttons = NSStackView()

    private static let width: CGFloat = 260
    private static let prompt = "Enter your Latch PIN to allow access."
    /// macOS 26 alerts are left-aligned glass; earlier ones are centered.
    private static var isGlass: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    init(locker: Locker) {
        self.locker = locker
        let window = LockPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 240),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Above normal windows, below the system Touch ID dialog.
        window.level = .modalPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        super.init(window: window)
        buildUI()
        cover.onClick = { [weak self] in self?.bringToFront() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `opened` means someone just went to the app, rather than Latch locking
    /// one that was already in front.
    func show(for app: NSRunningApplication, opened: Bool) {
        // Already up for this app: bring it forward, but keep what was typed
        // and any Touch ID prompt in progress.
        if window?.isVisible == true, self.app?.processIdentifier == app.processIdentifier {
            bringToFront()
            return
        }
        ActivityLog.record(
            .promptShown, subject: app.bundleIdentifier ?? "", name: app.localizedName ?? "",
            ["because": opened ? "someone opened the app" : "it was in front when Latch locked it"]
        )
        if opened { SecurityEvents.opened(app) }
        cancelTouchID()
        prepare(for: app, touchID: UserDefaults.standard.bool(forKey: "touchIDEnabled") && Self.canUseTouchID)
        center()
        bringToFront()
        if !touchIDButton.isHidden {
            attemptTouchID()
        } else {
            window?.makeFirstResponder(pinField)
        }
    }

    /// Fills in the prompt for an app, without putting it on screen.
    func prepare(for app: NSRunningApplication, touchID: Bool) {
        endPhoneUnlock()
        self.app = app
        pinField.stringValue = ""
        titleLabel.stringValue = "“\(app.localizedName ?? "App")” is locked by Latch."
        messageLabel.stringValue = Self.prompt
        iconView.image = app.icon
        touchIDButton.isHidden = !touchID
        phoneButton.isHidden = PhoneStore.phones().isEmpty
        layoutButtons()
    }

    /// In the middle of the display in use.
    private func center() {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            return window.center()
        }
        window.setFrameOrigin(NSPoint(
            x: (screen.frame.midX - window.frame.width / 2).rounded(),
            y: (screen.frame.midY - window.frame.height / 2).rounded()
        ))
    }

    /// Covers the screen before there is anything else to show.
    func coverScreen() {
        cover.show()
    }

    var isShowing: Bool { window?.isVisible == true }

    func bringToFront() {
        cover.show()
        NSApp.activate(ignoringOtherApps: true)
        window?.orderFrontRegardless()
        window?.makeKey()
    }

    func hide() {
        cancelTouchID()
        endPhoneUnlock()
        cover.hide()
        pinField.stringValue = ""
        window?.orderOut(nil)
    }

    private func buildUI() {
        guard let window else { return }
        let contentView = makeBackground(in: window)
        let alignment: NSTextAlignment = Self.isGlass ? .natural : .center

        titleLabel.font = .boldSystemFont(ofSize: 13)
        messageLabel.font = .systemFont(ofSize: Self.isGlass ? 13 : 11)
        for label in [titleLabel, messageLabel] {
            label.alignment = alignment
            label.isSelectable = false
        }
        iconView.imageScaling = .scaleProportionallyUpOrDown

        pinField.placeholderString = "PIN"
        pinField.target = self
        pinField.action = #selector(unlockWithPIN)
        // Only Return submits; clicking Cancel must not count as an attempt.
        pinField.cell?.sendsActionOnEndEditing = false

        unlockButton.action = #selector(unlockWithPIN)
        unlockButton.keyEquivalent = "\r"
        touchIDButton.action = #selector(touchIDTapped)
        phoneButton.action = #selector(phoneTapped)
        usePINButton.action = #selector(usePIN)
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1b}"
        for button in [unlockButton, touchIDButton, phoneButton, usePINButton, cancelButton] {
            button.target = self
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        buttons.spacing = 8
        buttons.distribution = .fillEqually

        // White behind the code, so it scans in dark mode too.
        qrView.wantsLayer = true
        qrView.layer?.backgroundColor = NSColor.white.cgColor
        qrView.layer?.cornerRadius = 12
        qrView.imageScaling = .scaleProportionallyUpOrDown
        qrView.setAccessibilityLabel("QR code to unlock with your iPhone")
        qrView.isHidden = true
        entry.orientation = .vertical
        entry.addArrangedSubview(pinField)
        entry.addArrangedSubview(qrView)

        let views: [NSView] = [iconView, titleLabel, messageLabel, entry, buttons]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        for label in [titleLabel, messageLabel] {
            label.preferredMaxLayoutWidth = Self.width - 40
        }
        func inset(_ view: NSView, by margin: CGFloat) -> [NSLayoutConstraint] {
            [view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: margin),
             view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin)]
        }
        let iconPosition = Self.isGlass
            ? iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20)
            : iconView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        NSLayoutConstraint.activate(
            inset(titleLabel, by: 20) + inset(messageLabel, by: 20) + inset(entry, by: 16) + inset(buttons, by: 16) + [
                contentView.widthAnchor.constraint(equalToConstant: Self.width),
                iconPosition,
                iconView.widthAnchor.constraint(equalToConstant: 64),
                iconView.heightAnchor.constraint(equalToConstant: 64),
                iconView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
                titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 16),
                messageLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
                entry.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 16),
                pinField.heightAnchor.constraint(equalToConstant: 24),
                pinField.widthAnchor.constraint(equalTo: entry.widthAnchor),
                qrView.widthAnchor.constraint(equalTo: entry.widthAnchor),
                qrView.heightAnchor.constraint(equalTo: qrView.widthAnchor),
                buttons.topAnchor.constraint(equalTo: entry.bottomAnchor, constant: 16),
                buttons.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
            ]
        )
    }

    /// The system's alert background: Liquid Glass on macOS 26, a blurred
    /// material before that. Returns the view to put the controls in.
    private func makeBackground(in window: NSWindow) -> NSView {
        window.isOpaque = false
        window.backgroundColor = .clear
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            let content = NSView()
            glass.contentView = content
            glass.cornerRadius = 26
            window.contentView = glass
            return content
        }
        #endif
        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.state = .active
        window.contentView = blur
        return blur
    }

    /// Two buttons sit side by side, three are stacked, as in system alerts.
    private func layoutButtons() {
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let order: [NSButton]
        if isShowingCode {
            order = [cancelButton, usePINButton]
        } else {
            let extra = [touchIDButton, phoneButton].filter { !$0.isHidden }
            order = extra.isEmpty ? [cancelButton, unlockButton] : [unlockButton] + extra + [cancelButton]
        }
        let stacked = order.count > 2
        buttons.orientation = stacked ? .vertical : .horizontal
        // Stacked buttons must fill the width; `.width` does that when vertical.
        buttons.alignment = stacked ? .width : .centerY
        order.forEach(buttons.addArrangedSubview)
        resizeToFit()
    }

    /// Grows or shrinks from the top edge.
    private func resizeToFit() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = content.fittingSize.height
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size = NSSize(width: Self.width, height: height)
        window.setFrame(frame, display: true)
    }

    @objc private func unlockWithPIN() {
        let pin = pinField.stringValue
        guard !pin.isEmpty else { return }
        switch PINGate.shared.check(pin, context: context) {
        case .correct: locker?.unlock(with: .pin)
        case .wrong: fail("Wrong PIN. Try again.")
        case .lockedOut: fail("Too many attempts. Try again in 30 seconds.")
        }
    }

    @objc private func cancel() {
        locker?.cancelUnlock()
    }

    // MARK: - iPhone

    @objc private func phoneTapped() {
        guard let app else { return }
        cancelTouchID()
        let code = phone.beginUnlock(
            appID: app.bundleIdentifier ?? "", appName: app.localizedName ?? "App",
            onApproved: { [weak self] phone in
                // Cancelled, or now asking about another app.
                guard let self, self.isShowingCode, self.window?.isVisible == true,
                      self.app?.processIdentifier == app.processIdentifier else { return }
                PINGate.shared.unlockedWithoutPIN()
                self.locker?.unlock(with: .phone(phone))
            },
            onFailure: { [weak self] failure in
                switch failure {
                case .expired: self?.leavePhoneUnlock("The code expired. Enter your PIN or try again.")
                case .network: self?.leavePhoneUnlock("Latch cannot use the local network. Enter your PIN.")
                }
            }
        )
        guard let code else { return leavePhoneUnlock("Could not make a code. Enter your PIN.") }
        showCode(code)
    }

    /// Internal so the layout can be checked without a paired phone.
    func showCode(_ code: NSImage) {
        isShowingCode = true
        qrView.image = code
        qrView.isHidden = false
        pinField.stringValue = ""
        pinField.isHidden = true
        messageLabel.stringValue = "Scan with Latch Remote on your iPhone."
        layoutButtons()
    }

    @objc private func usePIN() {
        leavePhoneUnlock(Self.prompt)
    }

    private func leavePhoneUnlock(_ message: String) {
        endPhoneUnlock()
        messageLabel.stringValue = message
        layoutButtons()
        window?.makeFirstResponder(pinField)
    }

    /// The user left the Mac: a code left on screen must not work.
    func userLeft() {
        if isShowingCode { leavePhoneUnlock(Self.prompt) }
    }

    /// Makes the code on screen, if any, worthless.
    private func endPhoneUnlock() {
        phone.cancel()
        isShowingCode = false
        qrView.image = nil
        qrView.isHidden = true
        pinField.isHidden = false
    }

    private var context: String { app?.bundleIdentifier ?? "unknown-app" }

    private static var canUseTouchID: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    @objc private func touchIDTapped() {
        attemptTouchID()
    }

    private func cancelTouchID() {
        touchIDContext?.invalidate()
        touchIDContext = nil
    }

    private func attemptTouchID() {
        cancelTouchID()
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            // Biometrics unavailable right now; fall back to the PIN field.
            touchIDButton.isHidden = true
            layoutButtons()
            window?.makeFirstResponder(pinField)
            return
        }
        touchIDContext = context
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "Unlock \(app?.localizedName ?? "this app")"
        ) { [weak self] success, error in
            DispatchQueue.main.async {
                // A cancelled prompt must not unlock a different app.
                guard let self, self.touchIDContext === context else { return }
                self.touchIDContext = nil
                if success {
                    PINGate.shared.unlockedWithoutPIN()
                    self.locker?.unlock(with: .touchID)
                } else {
                    // Not for a cancelled prompt or a choice to use the PIN.
                    if let code = (error as? LAError)?.code,
                       code == .authenticationFailed || code == .biometryLockout {
                        PINGate.shared.touchIDRejected(context: self.context)
                    }
                    self.window?.makeFirstResponder(self.pinField)
                }
            }
        }
    }

    private func fail(_ message: String) {
        pinField.stringValue = ""
        messageLabel.stringValue = message
        resizeToFit()
        shake()
        window?.makeFirstResponder(pinField)
    }

    /// The system's "that was wrong" gesture.
    private func shake() {
        guard let window, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let origin = window.frame.origin
        let animation = CAKeyframeAnimation()
        animation.values = [0, -8, 8, -8, 8, -4, 0].map {
            NSValue(point: NSPoint(x: origin.x + $0, y: origin.y))
        }
        animation.duration = 0.35
        window.animations = ["frameOrigin": animation]
        window.animator().setFrameOrigin(origin)
    }
}
