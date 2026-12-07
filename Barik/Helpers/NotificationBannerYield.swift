import AppKit
import Combine

/// The notification banners on screen, in screen coordinates from the top
/// left, so the bar can let them show over it and take the pointer.
///
/// On macOS 27 banners are drawn in one full-screen Notification Center window
/// at window level 23, which is also there while the center itself is open.
/// Each banner is a group with the `AXNotificationCenterBanner` subrole; so is
/// each notification in the open center, where one arriving at the top sits
/// under the bar just as a banner does. The window list says cheaply whether
/// that window is up; only then are they read through Accessibility, and only
/// near the top of the screen, where the bar is.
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
        collectBanners(in: AXUIElementCreateApplication(pid), depth: 0, into: &frames)
        return frames
    }

    /// Below this, nothing reaches the bar: the open center's list and
    /// widgets further down aren't read.
    private static let lowestReadY: CGFloat = 120

    private static func collectBanners(
        in element: AXUIElement, depth: Int, into frames: inout [CGRect]
    ) {
        guard depth < 10 else { return }
        let frame = element.frame
        if let frame, frame.minY > lowestReadY { return }
        if element.string(kAXSubroleAttribute) == "AXNotificationCenterBanner" {
            if let frame, frame.width > 0 { frames.append(frame) }
            return
        }
        let children =
            depth == 0 ? element.elements(kAXWindowsAttribute) : element.children
        for child in children {
            collectBanners(in: child, depth: depth + 1, into: &frames)
        }
    }
}

/// Lets notification banners take the pointer from Barik's bar.
///
/// Banners sit below MenuBarAgent's level-25 click shield, and while the menu
/// bar is hidden Barik's bar sits above it, so a banner's top edge, including
/// the dismiss button that hangs past its corner, is under the bar: the bar
/// would take the pointer, and the button would disappear. While the pointer
/// is on or next to a banner, `isYielding` turns on so the owner can drop the
/// bar below it; it turns off once the pointer leaves or the banner goes.
///
/// The pointer is polled while a banner is up rather than watched from the
/// bar: the bar leaves a hole where each banner is, so it doesn't see the
/// pointer arrive on one, only once it reaches the button's part past the
/// banner's edge, and the banner, losing the pointer to the bar there, hid
/// the button.
final class NotificationBannerYield {
    /// How far past a banner's edges the pointer still counts as on it: its
    /// dismiss button hangs past the top left corner.
    static let reach: CGFloat = 14

    private let onChange: () -> Void
    private let banners = NotificationBanners.shared
    private var bannersChange: AnyCancellable?
    private var poll: Timer?

    private(set) var isYielding = false

    /// `onChange` runs on the main thread whenever `isYielding` changes.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        banners.start()
        bannersChange = banners.$frames.sink { [weak self] frames in
            self?.watchPointer(while: !frames.isEmpty)
        }
    }

    private func watchPointer(while bannersShown: Bool) {
        guard bannersShown else {
            poll?.invalidate()
            poll = nil
            setYielding(false)
            return
        }
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.setYielding(self.pointerIsOnBanner())
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func setYielding(_ yielding: Bool) {
        guard isYielding != yielding else { return }
        isYielding = yielding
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
