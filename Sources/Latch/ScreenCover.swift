import AppKit

/// A frosted cover over every display while the prompt is up, so nothing of a
/// locked app can be read if it shows a window before Latch hides it again.
///
/// Sits just below the prompt and leaves the Dock and menu bar usable, so
/// switching to another app still gets rid of it.
final class ScreenCover {
    static let enabledKey = "coverScreen"
    static let level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue - 1)

    /// Someone clicked the cover instead of the prompt.
    var onClick: () -> Void = {}

    private var windows: [NSWindow] = []
    private var isShown = false
    private var screenObserver: NSObjectProtocol?

    init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.isShown else { return }
            self.fit()
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Appears at once: fading in would leave a gap.
    func show() {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return hide() }
        isShown = true
        fit()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        for window in windows {
            window.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup({
                $0.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
                window.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // Shown again in the meantime.
                if self?.isShown != true { window.orderOut(nil) }
            })
        }
    }

    /// One window per display, over all of it.
    private func fit() {
        let screens = NSScreen.screens
        while windows.count > screens.count { windows.removeLast().orderOut(nil) }
        while windows.count < screens.count { windows.append(makeWindow()) }
        for (window, screen) in zip(windows, screens) {
            window.setFrame(screen.frame, display: false)
            (window.contentView as? CoverView)?.update()
            NSAnimationContext.runAnimationGroup {
                // Also ends a fade-out in progress.
                $0.duration = 0
                window.animator().alphaValue = 1
            }
            window.alphaValue = 1
            window.ignoresMouseEvents = false
            window.orderFrontRegardless()
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.level = Self.level
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.hasShadow = false
        window.isOpaque = false
        window.backgroundColor = .clear
        let view = CoverView()
        view.onClick = { [weak self] in self?.onClick() }
        window.contentView = view
        return window
    }
}

private final class CoverView: NSView {
    var onClick: () -> Void = {}
    private let blur = NSVisualEffectView()
    private let tint = NSView()

    init() {
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        blur.material = .fullScreenUI
        blur.blendingMode = .behindWindow
        blur.state = .active
        tint.wantsLayer = true
        for view in [blur, tint] {
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
        setAccessibilityLabel("Screen covered by Latch")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Blur alone leaves large text and shapes recognizable.
    func update() {
        let isOpaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        tint.layer?.backgroundColor = NSColor(white: 0.08, alpha: isOpaque ? 1 : 0.8).cgColor
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { self }
    override func mouseDown(with event: NSEvent) { onClick() }
}
