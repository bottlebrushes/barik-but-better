import AppKit

/// Lets Notification Center banners take the pointer from Barik's bar.
///
/// On macOS 27 banners (and the hover state that shows their dismiss button)
/// are drawn in one Notification Center window at window level 23, below
/// MenuBarAgent's level-25 click shield. While the menu bar is hidden Barik's
/// bar sits above that shield, so a banner's top edge, including its dismiss
/// button, is under the bar: moving the pointer there hovers the bar instead
/// of the banner, and the button disappears.
///
/// When the pointer enters the banner area of the bar while a banner is on
/// screen, `isYielding` turns on so the owner can drop the bar below the
/// banner. It turns off once the banner is gone or the pointer leaves the
/// banner area. Uses only the public window list (owner, layer, bounds),
/// which needs no permission.
final class NotificationBannerYield: NSResponder {
    private static let notificationCenterBundleID = "com.apple.notificationcenterui"
    /// Banners sit at the top right; this covers their width plus the dismiss
    /// button that hangs past their left edge.
    private static let bannerAreaWidth: CGFloat = 400
    /// How far below the top of the screen the pointer may go while the bar
    /// yields (banners are about 60 pt tall and start below the bar).
    private static let bannerAreaHeight: CGFloat = 200

    private let onChange: () -> Void
    private weak var panel: NSPanel?
    private var trackingArea: NSTrackingArea?
    private var releaseTimer: Timer?

    private(set) var isYielding = false

    /// `onChange` runs on the main thread whenever `isYielding` changes.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Watches the pointer over `panel`'s content view.
    func attach(to panel: NSPanel) {
        guard let view = panel.contentView else { return }
        if let trackingArea { view.removeTrackingArea(trackingArea) }
        self.panel = panel
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        view.addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { pointerMovedOverBar() }
    override func mouseMoved(with event: NSEvent) { pointerMovedOverBar() }

    private func pointerMovedOverBar() {
        guard !isYielding, pointerInBannerArea(), Self.bannerIsOnScreen() else { return }
        setYielding(true)
        // The bar no longer sees the pointer once it is below the banner, so
        // check for the end of the banner (or of the hover) on a timer.
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) {
            [weak self] _ in
            guard let self else { return }
            if !self.pointerInBannerArea() || !Self.bannerIsOnScreen() {
                self.setYielding(false)
            }
        }
    }

    private func setYielding(_ yielding: Bool) {
        guard isYielding != yielding else { return }
        isYielding = yielding
        if !yielding {
            releaseTimer?.invalidate()
            releaseTimer = nil
        }
        onChange()
    }

    private func pointerInBannerArea() -> Bool {
        guard let screen = panel?.screen ?? NSScreen.main else { return false }
        let pointer = NSEvent.mouseLocation
        let frame = screen.frame
        return pointer.x >= frame.maxX - Self.bannerAreaWidth
            && pointer.y >= frame.maxY - Self.bannerAreaHeight
    }

    /// Notification Center keeps an on-screen window above the desktop only
    /// while a banner or alert is showing, or while the center itself is open.
    /// The open center isn't a banner: yielding to it would drop the bar under
    /// MenuBarAgent's click shield, and the click that closes the center would
    /// reveal the system menu bar instead, sliding the bar down and back up.
    private static func bannerIsOnScreen() -> Bool {
        guard
            let notificationCenter = NSRunningApplication.runningApplications(
                withBundleIdentifier: notificationCenterBundleID
            ).first,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        let pid = notificationCenter.processIdentifier
        let hasWindow = windows.contains { window in
            (window[kCGWindowOwnerPID as String] as? pid_t) == pid
                && ((window[kCGWindowLayer as String] as? Int) ?? 0) > 0
        }
        return hasWindow && !isCenterOpen(pid: pid)
    }

    /// The open center is a system dialog window; banners are not.
    private static func isCenterOpen(pid: pid_t) -> Bool {
        var windows: AnyObject?
        AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &windows)
        return (windows as? [AXUIElement] ?? []).contains { window in
            var subrole: AnyObject?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
            return subrole as? String == "AXSystemDialog"
        }
    }
}
