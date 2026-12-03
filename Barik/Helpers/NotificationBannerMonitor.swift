import AppKit
import ApplicationServices

/// Tracks whether a Notification Center banner overlaps Barik's bar.
///
/// On macOS 27 every banner (and its hover state with the dismiss button) is
/// drawn in one full-screen Notification Center window at window level 23,
/// below MenuBarAgent's level-25 click shield. Barik's bar sits above that
/// shield while the menu bar is hidden, so it covers the top of each banner.
/// The owner of this monitor drops the bar's level while a banner overlaps it.
///
/// Event-driven through an `AXObserver` on the Notification Center process:
/// window creation, layout changes and element destruction re-evaluate the
/// banners' frames. Needs Accessibility permission; without it the monitor
/// prompts once and stays idle until permission is granted.
final class NotificationBannerMonitor {
    private static let bundleIdentifier = "com.apple.notificationcenterui"
    private static let bannerSubrole = "AXNotificationCenterBanner"
    private static let observedNotifications = [
        kAXWindowCreatedNotification,
        kAXLayoutChangedNotification,
        kAXUIElementDestroyedNotification,
    ]

    private let barHeight: () -> CGFloat
    private let onChange: () -> Void
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var accessibilityObserver: NSObjectProtocol?

    /// Whether any banner currently reaches into the bar.
    private(set) var isBannerOverlappingBar = false

    /// `barHeight` is the bar's height from the top of the screen in points.
    /// `onChange` runs on the main queue whenever `isBannerOverlappingBar`
    /// changes.
    init(barHeight: @escaping () -> CGFloat, onChange: @escaping () -> Void) {
        self.barHeight = barHeight
        self.onChange = onChange

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ] {
            workspaceObservers.append(
                workspace.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                        as? NSRunningApplication
                    guard app?.bundleIdentifier == Self.bundleIdentifier else { return }
                    self?.attach()
                })
        }

        if SystemUIHelper.checkAccessibilityPermissions() {
            attach()
        } else {
            // The trust flag lags the notification slightly.
            accessibilityObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.accessibility.api"), object: nil,
                queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.attach() }
            }
        }
    }

    deinit {
        detach()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        if let accessibilityObserver {
            DistributedNotificationCenter.default().removeObserver(accessibilityObserver)
        }
    }

    /// (Re)attaches to the running Notification Center process.
    private func attach() {
        detach()
        guard AXIsProcessTrusted(),
            let pid = NSRunningApplication.runningApplications(
                withBundleIdentifier: Self.bundleIdentifier
            ).first?.processIdentifier
        else {
            evaluate()
            return
        }

        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<NotificationBannerMonitor>.fromOpaque(refcon)
                .takeUnretainedValue().evaluate()
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success,
            let newObserver
        else { return }

        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.observedNotifications {
            AXObserverAddNotification(newObserver, app, notification as CFString, refcon)
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        application = app
        evaluate()
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        application = nil
    }

    private func evaluate() {
        let overlapping = application.map(bannerOverlapsBar) ?? false
        guard overlapping != isBannerOverlappingBar else { return }
        isBannerOverlappingBar = overlapping
        onChange()
    }

    private func bannerOverlapsBar(in app: AXUIElement) -> Bool {
        let barBottom = barHeight()
        let windows: [AXUIElement] = Self.value(of: app, kAXWindowsAttribute) ?? []
        return windows.contains { window in
            Self.containsBanner(in: window, depth: 0) { banner in
                guard let origin: AXValue = Self.value(of: banner, kAXPositionAttribute)
                else { return false }
                var point = CGPoint.zero
                AXValueGetValue(origin, .cgPoint, &point)
                return point.y < barBottom
            }
        }
    }

    /// Depth-first search for a banner matching `predicate`. Banners sit four
    /// levels below their window (window > hosting view > group > scroll area).
    private static func containsBanner(
        in element: AXUIElement, depth: Int, where predicate: (AXUIElement) -> Bool
    ) -> Bool {
        if (value(of: element, kAXSubroleAttribute) as String?) == bannerSubrole {
            return predicate(element)
        }
        guard depth < 6 else { return false }
        let children: [AXUIElement] = value(of: element, kAXChildrenAttribute) ?? []
        return children.contains {
            containsBanner(in: $0, depth: depth + 1, where: predicate)
        }
    }

    private static func value<T>(of element: AXUIElement, _ attribute: String) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? T
    }
}
