import AppKit
import os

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
            let controlCenter = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.controlcenter"
            ).first.map { AXUIElementCreateApplication($0.processIdentifier) }
            followPanel(under: anchor, top: top, screenWidth: screen.width) {
                controlCenter.flatMap(panelWindow(of:))
            }
            // The revealed menu bar takes about half a second to hide again
            // once its panel closes; showing it before then would flash it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { cloak.uncover() }
        }
    }

    /// Calls `onClick` on the main thread for every mouse button press, in
    /// Barik or any other application, until stopped.
    private final class OutsideClickMonitor {
        private var monitors: [Any] = []

        init(onClick: @escaping () -> Void) {
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in onClick() }) {
                monitors.append(global)
            }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
                onClick()
                return event
            }) {
                monitors.append(local)
            }
        }

        func stop() {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        }
    }

    /// Opens a status item's popover just below `anchor` (the icon clicked,
    /// in the bar or the tray) rather than under the item in the hidden system
    /// menu bar, and keeps the menu bar invisible while the popover, or the
    /// item's menu, is up. Menus can't be moved: they open where the item is,
    /// under the invisible menu bar. Call on the main thread, before pressing
    /// the item.
    ///
    /// A popover closes when its own application is clicked away from, and
    /// that application isn't the active one here, so a click anywhere else
    /// closes it too. `onClose` runs on the main thread once the popover or
    /// menu has closed.
    static func holdStatusItemPopup(
        pid: pid_t, under anchor: CGRect, onClose: (() -> Void)? = nil
    ) {
        let cloak = SystemMenuBarCloak.shared
        cloak.cover()
        let barHeight = ConfigManager.shared.config.experimental.foreground.resolveHeight()
        let top = max(barHeight, anchor.maxY)
        let screen = NSScreen.screens.first?.frame ?? .zero
        let application = AXUIElementCreateApplication(pid)
        heldApplication = application
        let dismissal = OutsideClickMonitor {
            guard let popover = popover(of: application), let frame = frame(of: popover),
                !frame.contains(pointer())
            else { return }
            AXUIElementPerformAction(popover, kAXCancelAction as CFString)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            followPanel(
                under: anchor, top: top, screenWidth: screen.width,
                find: { popover(of: application) },
                keepsOpen: { isStatusMenuOpen(of: application) })
            DispatchQueue.main.async {
                dismissal.stop()
                if let held = heldApplication, CFEqual(held, application) { heldApplication = nil }
                onClose?()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { cloak.uncover() }
        }
    }

    /// The application whose status item popup is up, opened by
    /// `holdStatusItemPopup`. Main thread only.
    private static var heldApplication: AXUIElement?

    /// Counts `followPanel` calls; only the latest keeps moving its panel.
    private static let followGenerations = OSAllocatedUnfairLock(initialState: 0)

    /// Whether the pointer is on the popover of the status item held open.
    /// Main thread only.
    static func isPointerOnHeldPopup() -> Bool {
        guard let heldApplication, let popover = popover(of: heldApplication),
            let frame = frame(of: popover)
        else { return false }
        return frame.contains(pointer())
    }

    /// The pointer, in screen coordinates from the top left.
    private static func pointer() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: mouse.x, y: height - mouse.y)
    }

    /// Moves the panel `find` returns so its visible part is centered under
    /// `anchor` and starts a little below `top`, kept on screen, and holds it
    /// there until it closes. Returns once the panel has closed and
    /// `keepsOpen` is false, or after 2 s without either. Blocks; call off the
    /// main thread.
    ///
    /// The panel appears under the system's item and grows from there as it
    /// opens, so for its first moments this corrects it every few
    /// milliseconds; each frame it shows elsewhere is a jump.
    ///
    /// Where the visible part sits in the window is measured only while the
    /// window is still and hasn't just been moved: right after a move, its
    /// contents report where they were for a moment, and measuring them then
    /// sent the window back and forth, shaking it. And should something
    /// else keep moving it back, this backs off rather than shaking it.
    ///
    /// Only the latest call moves anything: Control Center shows each of its
    /// panels in the same window, so the call for a panel opened before
    /// (Wi-Fi, say) would otherwise keep pulling the next one (Bluetooth)
    /// back under its own widget, the two bouncing it between them.
    private static func followPanel(
        under anchor: CGRect, top: CGFloat, screenWidth: CGFloat,
        find: () -> AXUIElement?, keepsOpen: () -> Bool = { false }
    ) {
        let generation = followGenerations.withLock { generation in
            generation += 1
            return generation
        }
        func isSuperseded() -> Bool { followGenerations.withLock { $0 != generation } }
        let margin: CGFloat = 8
        let gap: CGFloat = 10
        let deadline = Date().addingTimeInterval(2)
        var panel: AXUIElement?
        var placedAt: Date?
        /// The visible part, relative to the window's origin.
        var content: CGRect?
        var lastFrame: CGRect?
        var lastMove = Date.distantPast
        var moves: [Date] = []
        while !isSuperseded() {
            if panel.flatMap(frame(of:)) == nil {
                panel = find()
                content = nil
                lastFrame = nil
            }
            guard let current = panel, let frame = frame(of: current) else {
                panel = nil
                if (placedAt != nil || Date() > deadline) && !keepsOpen() { return }
                usleep(placedAt == nil ? 4_000 : 100_000)
                continue
            }
            let now = Date()
            let isStill = frame == lastFrame && now.timeIntervalSince(lastMove) > 0.05
            lastFrame = frame
            if content == nil || isStill, let visible = contentFrame(of: current) {
                // Around some panels (Control Center's) the window is mostly
                // transparent, and starts at the top of the screen rather
                // than below the menu bar.
                content = visible.offsetBy(dx: -frame.minX, dy: -frame.minY)
            }
            guard let content else {
                if placedAt == nil, now > deadline { return }
                usleep(4_000)
                continue
            }
            let contentMidX = min(
                max(anchor.midX, margin + content.width / 2),
                screenWidth - margin - content.width / 2)
            var position = CGPoint(x: contentMidX - content.midX, y: top + gap - content.minY)
            let placed = placedAt ?? now
            placedAt = placed
            let isOpening = now.timeIntervalSince(placed) < 0.8
            moves.removeAll { now.timeIntervalSince($0) > 1 }
            if abs(position.x - frame.minX) > 0.5 || abs(position.y - frame.minY) > 0.5,
                isOpening || moves.count < 4,
                let value = AXValueCreate(.cgPoint, &position)
            {
                AXUIElementSetAttributeValue(current, kAXPositionAttribute as CFString, value)
                lastMove = now
                if !isOpening { moves.append(now) }
            }
            // After it has opened, Control Center can still move it back as
            // its contents change.
            usleep(isOpening ? 4_000 : 100_000)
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

    /// The popover an application shows.
    private static func popover(of application: AXUIElement) -> AXUIElement? {
        popoverAtItsWindow(of: application) ?? focusedPopover(of: application)
    }

    /// A popover is a window of its own, at the status bar's level. Looked up
    /// at that window's position, it is there as soon as it is drawn; what
    /// has focus only gets there about half a second later.
    private static func popoverAtItsWindow(of application: AXUIElement) -> AXUIElement? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(application, &pid) == .success,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                (window[kCGWindowLayer as String] as? Int ?? 0) >= statusLevel,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            var element: AXUIElement?
            guard
                AXUIElementCopyElementAtPosition(
                    application, Float(rect.midX), Float(rect.midY), &element) == .success,
                let element, let popover = ancestor(of: element, role: "AXPopover")
            else { continue }
            return popover
        }
        return nil
    }

    private static func focusedPopover(of application: AXUIElement) -> AXUIElement? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(
            application, kAXFocusedUIElementAttribute as CFString, &value)
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return ancestor(of: value as! AXUIElement, role: "AXPopover")
    }

    /// `element` or the nearest element above it with `role`.
    private static func ancestor(of element: AXUIElement, role: String) -> AXUIElement? {
        var element = element
        for _ in 0..<15 {
            var value: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
            if value as? String == role { return element }
            var parent: AnyObject?
            guard
                AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent)
                    == .success,
                let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    /// An open status item menu shows up as a menu under the application's
    /// status item; closed, it isn't there.
    private static func isStatusMenuOpen(of application: AXUIElement) -> Bool {
        func children(_ element: AXUIElement) -> [AXUIElement] {
            var value: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        func role(_ element: AXUIElement) -> String? {
            var value: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
            return value as? String
        }
        // The application's main menu bar is also a menu bar, and its menus
        // are there while closed; its status items' bar is the narrow one.
        let statusBars = children(application).filter {
            role($0) == kAXMenuBarRole && (frame(of: $0)?.width ?? .infinity) < 500
        }
        return statusBars.flatMap(children).contains { item in
            children(item).contains { role($0) == kAXMenuRole }
        }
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

    /// The window server drops the menu bar's alpha when displays are
    /// reconfigured (e.g. Screen Mirroring starting), leaving the system menu
    /// bar showing over Barik's while `isActive` still claims it is hidden.
    func reassert() {
        guard let setInsetAndAlpha, covers > 0 else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 0)
    }

    func uncover() {
        guard let setInsetAndAlpha, covers > 0 else { return }
        covers -= 1
        guard covers == 0 else { return }
        _ = setInsetAndAlpha(connection, 0, 1, 1)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
