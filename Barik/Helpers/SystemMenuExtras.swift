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

    /// Presses the first of `items` that is in the system menu bar and moves
    /// the panel it opens under `anchor` (the widget's frame, in screen
    /// coordinates from the top left), keeping the system menu bar invisible
    /// while the panel is up. Calls `fallback` when there is no item to press.
    /// Call on the main thread; `fallback` runs there too. Needs Accessibility.
    static func open(_ items: [Item], under anchor: CGRect, fallback: @escaping () -> Void) {
        let cloak = SystemMenuBarCloak.shared
        cloak.cover()
        let top = ConfigManager.shared.config.experimental.foreground.resolveHeight()
        let screen = NSScreen.screens.first?.frame ?? .zero
        DispatchQueue.global(qos: .userInitiated).async {
            let pressed = items.contains { item in
                guard let element = element(for: item) else { return false }
                return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
            }
            guard pressed else {
                DispatchQueue.main.async {
                    cloak.uncover()
                    fallback()
                }
                return
            }
            followPanel(under: anchor, top: top, screenWidth: screen.width)
            // The revealed menu bar takes about half a second to hide again
            // once its panel closes; showing it before then would flash it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { cloak.uncover() }
        }
    }

    /// Moves the panel the press opened so its visible part is centered under
    /// `anchor` and starts a little below `top`, kept on screen, and holds it
    /// there until it closes. Returns once the panel has closed, or after 2 s
    /// without one opening. Blocks; call off the main thread.
    ///
    /// Polls every few milliseconds until it has moved the panel: it appears
    /// under the system's item first, and each frame it stays there shows as
    /// a jump.
    private static func followPanel(under anchor: CGRect, top: CGFloat, screenWidth: CGFloat) {
        guard
            let owner = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.controlcenter"
            ).first
        else { return }
        let controlCenter = AXUIElementCreateApplication(owner.processIdentifier)
        let margin: CGFloat = 8
        let gap: CGFloat = 10
        let deadline = Date().addingTimeInterval(2)
        var target: CGPoint?
        while true {
            guard let panel = panelWindow(of: controlCenter), let frame = frame(of: panel) else {
                if target != nil || Date() > deadline { return }
                usleep(4_000)
                continue
            }
            if target == nil {
                // Wait for the contents to be laid out: they are where to
                // center, the window around them is mostly transparent.
                guard let content = contentFrame(of: panel) else {
                    if Date() > deadline { return }
                    usleep(4_000)
                    continue
                }
                let shift = min(
                    max(anchor.midX - content.midX, margin - content.minX),
                    screenWidth - margin - content.maxX)
                // Control Center's own window starts at the top of the screen,
                // the others' below the menu bar: line up the contents.
                target = CGPoint(x: frame.minX + shift, y: frame.minY + top + gap - content.minY)
            }
            guard let target else { continue }
            // Control Center can move it back as its contents change.
            if abs(frame.minX - target.x) > 0.5 || abs(frame.minY - target.y) > 0.5 {
                var value = target
                if let axValue = AXValueCreate(.cgPoint, &value) {
                    AXUIElementSetAttributeValue(panel, kAXPositionAttribute as CFString, axValue)
                }
            }
            usleep(100_000)
        }
    }

    /// The panel's visible part: what its hosting view holds.
    private static func contentFrame(of panel: AXUIElement) -> CGRect? {
        func children(_ element: AXUIElement) -> [AXUIElement] {
            var value: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        let frames = children(panel).flatMap(children).compactMap(frame(of:))
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Control Center's panels are its system dialog windows.
    private static func panelWindow(of controlCenter: AXUIElement) -> AXUIElement? {
        var windows: AnyObject?
        AXUIElementCopyAttributeValue(controlCenter, kAXWindowsAttribute as CFString, &windows)
        return (windows as? [AXUIElement])?.first { window in
            var subrole: AnyObject?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole)
            return subrole as? String == "AXSystemDialog"
        }
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: AnyObject?
        var sizeValue: AnyObject?
        guard
            AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue)
                == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue)
                == .success,
            let positionValue, let sizeValue
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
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
/// can't leave the menu bar invisible. Main thread only.
final class SystemMenuBarCloak {
    static let shared = SystemMenuBarCloak()
    /// Posted when `isActive` changes.
    static let didChange = Notification.Name("SystemMenuBarCloakDidChange")

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias InsetAndAlphaFn = @convention(c) (Int32, Double, Double, Float) -> Int32

    private let connection: Int32
    private let setInsetAndAlpha: InsetAndAlphaFn?
    /// Panels still up; a second panel can open before the first's cover ends.
    private var covers = 0

    /// Whether the menu bar is being kept invisible.
    var isActive: Bool { covers > 0 }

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

    /// Each call needs a matching `uncover()`.
    func cover() {
        guard let setInsetAndAlpha else { return }
        covers += 1
        guard covers == 1 else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 0)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    func uncover() {
        guard let setInsetAndAlpha, covers > 0 else { return }
        covers -= 1
        guard covers == 0 else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 1)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
