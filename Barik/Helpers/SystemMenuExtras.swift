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

    /// Presses the first of `items` that is in the system menu bar, off the
    /// main thread, and calls `fallback` on the main thread when none is.
    /// Needs Accessibility.
    static func open(_ items: [Item], fallback: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            for item in items {
                if let element = element(for: item),
                    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
                {
                    return
                }
            }
            DispatchQueue.main.async(execute: fallback)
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
