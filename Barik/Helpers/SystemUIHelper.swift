import AppKit
import Foundation

/// Helper for triggering macOS system UI elements
final class SystemUIHelper {
    /// Opens the macOS Notification Center by pressing its shortcut: Globe-N
    /// (fn-N) unless `[keybinds.notifications]` names another. Pressing the
    /// system clock through Accessibility only flashes it open: Notification
    /// Center closes again when that press's menu session ends.
    ///
    /// Does nothing while the center is already open. The shortcut toggles
    /// it, and a click on the bar already closes it, as any click outside it
    /// does: pressing the shortcut as well sent it back out mid-close, so it
    /// slid right, back left, and only then closed.
    static func openNotificationCenter() {
        guard checkAccessibilityPermissions() else {
            print("Accessibility permissions not granted")
            return
        }
        let keybind = ConfigManager.shared.config.keybinds.notifications
        DispatchQueue.global(qos: .userInitiated).async {
            guard !isNotificationCenterOpen() else { return }
            press(keyCode: keybind.keyCode, flags: keybind.flags)
        }
    }

    /// The open center, unlike a banner in the same window, has the button
    /// that edits its widgets.
    private static func isNotificationCenterOpen() -> Bool {
        guard
            let notificationCenter = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.notificationcenterui"
            ).first
        else { return false }
        func contains(_ element: AXUIElement, depth: Int) -> Bool {
            guard depth < 6 else { return false }
            if element.string(kAXIdentifierAttribute) == "widget-editor-button" { return true }
            let children =
                depth == 0 ? element.elements(kAXWindowsAttribute) : element.children
            return children.contains { contains($0, depth: depth + 1) }
        }
        return contains(AXUIElementCreateApplication(notificationCenter.processIdentifier), depth: 0)
    }

    /// Presses a shortcut as a keyboard would, with the Globe (fn) key itself
    /// held around it when the shortcut uses it, since Globe shortcuts are
    /// matched on that key's own events.
    private static func press(keyCode: CGKeyCode, flags: CGEventFlags) {
        let globeKey: CGKeyCode = 63
        let usesGlobe = flags.contains(.maskSecondaryFn)
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            else { return }
            event.flags = flags
            event.post(tap: .cghidEventTap)
            usleep(20_000)
        }
        if usesGlobe { post(globeKey, down: true, flags: .maskSecondaryFn) }
        post(keyCode, down: true, flags: flags)
        post(keyCode, down: false, flags: flags)
        if usesGlobe { post(globeKey, down: false, flags: []) }
    }
    
    /// Opens the macOS Weather menu bar dropdown
    static func openWeatherDropdown() {
        let script = """
            tell application "System Events"
                tell process "ControlCenter"
                    try
                        click menu bar item "Weather" of menu bar 1
                    on error
                        -- Weather might not be in menu bar, try to open Weather app instead
                        tell application "Weather" to activate
                    end try
                end tell
            end tell
            """
        runAppleScript(script)
    }
    
    /// Opens the Weather app
    static func openWeatherApp() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Weather")!)
        // Fallback to opening Weather app directly
        if let weatherURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.weather") {
            NSWorkspace.shared.open(weatherURL)
        }
    }
    
    /// Runs an AppleScript
    @discardableResult
    private static func runAppleScript(_ script: String) -> String? {
        guard let appleScript = NSAppleScript(source: script) else {
            return nil
        }
        var error: NSDictionary?
        let result = appleScript.executeAndReturnError(&error)
        if let error = error {
            print("AppleScript Error: \(error)")
            return nil
        }
        return result.stringValue
    }
    
    /// Quick way to check for accessibility permissions
    static func checkAccessibilityPermissions() -> Bool {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        let accessEnabled = AXIsProcessTrustedWithOptions(options)
        return accessEnabled
    }

    /// Checks for accessibility permissions without showing the system prompt
    static var isAccessibilityTrusted: Bool {
        let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
        return AXIsProcessTrustedWithOptions(options)
    }
}
