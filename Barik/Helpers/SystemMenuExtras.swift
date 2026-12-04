import AppKit

/// Opens macOS's own menu bar panels (Wi-Fi, Battery, Sound, Control Center)
/// by pressing their items in the system menu bar through Accessibility, so a
/// widget can show the real panel instead of Barik's own popup.
enum SystemMenuExtras {
    /// The end of a system menu bar item's identifier,
    /// `com.apple.menuextra.<name>`.
    enum Item: String {
        case wifi, battery, sound, bluetooth, controlCenter = "controlcenter"
    }

    /// Presses the first of `items` that is in the system menu bar, keeping
    /// the menu bar itself invisible while its panel is up, and calls
    /// `fallback` when there is no item to press. Call on the main thread;
    /// `fallback` runs there too. Needs Accessibility.
    static func open(_ items: [Item], fallback: @escaping () -> Void) {
        SystemMenuBarCloak.shared.cover()
        DispatchQueue.global(qos: .userInitiated).async {
            for item in items {
                if let element = element(for: item),
                    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
                {
                    return
                }
            }
            DispatchQueue.main.async {
                SystemMenuBarCloak.shared.uncover()
                fallback()
            }
        }
    }

    /// From macOS 27 MenuBarAgent draws the system's items; Control Center did
    /// before.
    private static func element(for item: Item) -> AXUIElement? {
        let identifier = "com.apple.menuextra.\(item.rawValue)"
        for bundleID in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard
                let owner = NSRunningApplication.runningApplications(
                    withBundleIdentifier: bundleID
                ).first
            else { continue }
            var extras: AnyObject?
            guard
                AXUIElementCopyAttributeValue(
                    AXUIElementCreateApplication(owner.processIdentifier),
                    "AXExtrasMenuBar" as CFString, &extras) == .success,
                let extras, CFGetTypeID(extras) == AXUIElementGetTypeID()
            else { continue }
            if let element = descendant(of: extras as! AXUIElement, identifier: identifier) {
                return element
            }
        }
        return nil
    }

    private static func descendant(of element: AXUIElement, identifier: String) -> AXUIElement? {
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &value)
            == .success, value as? String == identifier
        {
            return element
        }
        var children: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
        for child in children as? [AXUIElement] ?? [] {
            if let match = descendant(of: child, identifier: identifier) { return match }
        }
        return nil
    }
}

/// Keeps the system menu bar invisible while a panel Barik opened from it is
/// up. Pressing a menu bar item reveals the auto-hidden menu bar along with
/// the item's panel, which would show the system's bar over Barik's.
///
/// Uses the private `SLSSetMenuBarInsetAndAlpha` (resolved at runtime, as
/// SketchyBar does). The window server undoes it when Barik exits, so a crash
/// can't leave the menu bar invisible.
final class SystemMenuBarCloak {
    static let shared = SystemMenuBarCloak()
    /// Posted on the main thread when `isActive` changes.
    static let didChange = Notification.Name("SystemMenuBarCloakDidChange")

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias InsetAndAlphaFn = @convention(c) (Int32, Double, Double, Float) -> Int32

    private let connection: Int32
    private let setInsetAndAlpha: InsetAndAlphaFn?

    /// Whether the menu bar is being kept invisible. Main thread only, like
    /// the rest of this class.
    private(set) var isActive = false
    private var watch: Timer?
    private var coveredAt = Date.distantPast
    private var panelSeen = false

    private init() {
        let skyLight = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        if let skyLight,
            let connectionSym = dlsym(skyLight, "SLSMainConnectionID"),
            let alphaSym = dlsym(skyLight, "SLSSetMenuBarInsetAndAlpha")
        {
            connection = unsafeBitCast(connectionSym, to: ConnectionFn.self)()
            setInsetAndAlpha = unsafeBitCast(alphaSym, to: InsetAndAlphaFn.self)
        } else {
            connection = 0
            setInsetAndAlpha = nil
        }
    }

    /// Hides the menu bar until the Control Center panel that opens next
    /// closes, or until 2 s pass without one opening.
    func cover() {
        guard let setInsetAndAlpha else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 0)
        coveredAt = Date()
        panelSeen = false
        setActive(true)
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.checkPanel()
        }
    }

    func uncover() {
        watch?.invalidate()
        watch = nil
        guard isActive, let setInsetAndAlpha else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 1)
        setActive(false)
    }

    private func checkPanel() {
        if Self.isControlCenterPanelShown() {
            panelSeen = true
            return
        }
        guard panelSeen || Date().timeIntervalSince(coveredAt) > 2 else { return }
        // The revealed menu bar takes about half a second to hide again once
        // its panel closes; showing it before then would flash it.
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            self?.uncover()
        }
    }

    private func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Control Center draws the menu bar items' panels at pop-up menu level.
    private static func isControlCenterPanelShown() -> Bool {
        guard
            let pid = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.controlcenter"
            ).first?.processIdentifier,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        let popUpMenuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return windows.contains { window in
            window[kCGWindowOwnerPID as String] as? pid_t == pid
                && window[kCGWindowLayer as String] as? Int ?? 0 >= popUpMenuLevel
        }
    }
}
