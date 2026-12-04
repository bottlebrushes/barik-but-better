import AppKit

/// The notification banners on screen, in screen coordinates from the top
/// left, so the bar can let them show over it and take the pointer.
///
/// On macOS 27 banners are drawn in one full-screen Notification Center window
/// at window level 23, which is also there while the center itself is open.
/// Each banner is a group with the `AXNotificationCenterBanner` subrole; so is
/// each notification in the open center, which alone also groups them in
/// `AXNotificationCenterBannerStack`s, and isn't a banner. The window list
/// says cheaply whether that window is up; only then are the banners read
/// through Accessibility.
final class NotificationBanners: ObservableObject {
    static let shared = NotificationBanners()

    @Published private(set) var frames: [CGRect] = []

    private static let notificationCenterBundleID = "com.apple.notificationcenterui"
    private var timer: Timer?

    /// Starts reading the banners a few times a second.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.update()
        }
    }

    private func update() {
        let frames = Self.read()
        if frames != self.frames { self.frames = frames }
    }

    private static func read() -> [CGRect] {
        guard
            let notificationCenter = NSRunningApplication.runningApplications(
                withBundleIdentifier: notificationCenterBundleID
            ).first,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }
        let pid = notificationCenter.processIdentifier
        let isShowing = windows.contains { window in
            (window[kCGWindowOwnerPID as String] as? pid_t) == pid
                && ((window[kCGWindowLayer as String] as? Int) ?? 0) > 0
        }
        guard isShowing else { return [] }
        var frames: [CGRect] = []
        var isCenterOpen = false
        collectBanners(
            in: AXUIElementCreateApplication(pid), depth: 0, into: &frames,
            isCenterOpen: &isCenterOpen)
        return isCenterOpen ? [] : frames
    }

    private static func collectBanners(
        in element: AXUIElement, depth: Int, into frames: inout [CGRect],
        isCenterOpen: inout Bool
    ) {
        guard depth < 8, !isCenterOpen else { return }
        switch element.string(kAXSubroleAttribute) {
        case "AXNotificationCenterBannerStack":
            isCenterOpen = true
            return
        case "AXNotificationCenterBanner":
            if let frame = element.frame, frame.width > 0 { frames.append(frame) }
            return
        default:
            break
        }
        let children =
            depth == 0 ? element.elements(kAXWindowsAttribute) : element.children
        for child in children {
            collectBanners(
                in: child, depth: depth + 1, into: &frames, isCenterOpen: &isCenterOpen)
        }
    }
}

/// Lets notification banners take the pointer from Barik's bar.
///
/// Banners sit below MenuBarAgent's level-25 click shield, and while the menu
/// bar is hidden Barik's bar sits above it, so a banner's top edge, including
/// the dismiss button that hangs past its corner, is under the bar: the bar
/// would take the pointer, and the button would disappear. While the pointer
/// is over a banner, `isYielding` turns on so the owner can drop the bar below
/// it; it turns off once the pointer leaves or the banner goes.
final class NotificationBannerYield: NSResponder {
    /// How far past a banner's edges the pointer still counts as on it: its
    /// dismiss button hangs past the top left corner.
    static let reach: CGFloat = 14

    private let onChange: () -> Void
    private weak var panel: NSPanel?
    private var trackingArea: NSTrackingArea?
    private var releaseTimer: Timer?
    private let banners = NotificationBanners.shared

    private(set) var isYielding = false

    /// `onChange` runs on the main thread whenever `isYielding` changes.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init()
        banners.start()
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
        guard !isYielding, pointerIsOnBanner() else { return }
        setYielding(true)
        // The bar no longer sees the pointer once it is below the banner, so
        // check for the end of the banner (or of the hover) on a timer.
        releaseTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) {
            [weak self] _ in
            guard let self, !self.pointerIsOnBanner() else { return }
            self.setYielding(false)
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

    private func pointerIsOnBanner() -> Bool {
        guard let screen = NSScreen.screens.first else { return false }
        let mouse = NSEvent.mouseLocation
        let pointer = CGPoint(x: mouse.x, y: screen.frame.maxY - mouse.y)
        return banners.frames.contains {
            $0.insetBy(dx: -Self.reach, dy: -Self.reach).contains(pointer)
        }
    }
}
