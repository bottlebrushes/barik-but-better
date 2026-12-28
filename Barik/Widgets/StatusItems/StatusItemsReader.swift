import AppKit
import ApplicationServices

/// The window server window behind an accessibility window element.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>)
    -> AXError

/// One menu bar status item belonging to another application, or one of the
/// system's own.
struct StatusItem: Identifiable, Equatable {
    /// Stable across launches, so hiding and pinning survive a restart: the
    /// identifier of one of Apple's extras, or the owner's bundle identifier,
    /// numbered when it has several items. Labels are left out because
    /// applications put their state in them.
    let id: String
    let name: String
    /// The full accessibility description, such as "Wi-Fi, connected, 3 bars".
    let detail: String
    let bundleIdentifier: String?
    let pid: pid_t
    /// Whether macOS itself owns the item.
    let isSystem: Bool
    /// Where the real item sits in the menu bar, in screen coordinates: for
    /// ordering, and for cutting its image out of the menu bar window.
    let frame: CGRect
    /// The menu bar window that draws it, from macOS 27.
    let windowID: CGWindowID?
    /// The element pressed to open the item's menu.
    let element: AXUIElement

    static func == (lhs: StatusItem, rhs: StatusItem) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.detail == rhs.detail
            && lhs.pid == rhs.pid && lhs.frame == rhs.frame && lhs.windowID == rhs.windowID
            && CFEqual(lhs.element, rhs.element)
    }
}

/// Finds the status items in the system menu bar through Accessibility.
///
/// From macOS 27 every status item is drawn by MenuBarAgent. Its
/// `AXExtrasMenuBar` lists only Apple's own extras, but its menu bar windows
/// hold one group per item, Apple's and every application's, and each group's
/// child belongs to the process that owns the item. Earlier releases publish
/// each application's items under that application's own `AXExtrasMenuBar`.
enum StatusItemsReader {
    private static let menuBarAgent = "com.apple.MenuBarAgent"
    private static let overflowIndicator = "menu-bar-overflow-indicator"
    private static let batteryExtra = "com.apple.menuextra.battery"

    static func read() -> [StatusItem] {
        let items = readMenuBarAgent() ?? readApplications()
        return uniqued(items.sorted { $0.frame.minX < $1.frame.minX })
    }

    // MARK: - macOS 27

    private static func readMenuBarAgent() -> [StatusItem]? {
        guard
            let agent = NSRunningApplication.runningApplications(
                withBundleIdentifier: menuBarAgent
            ).first
        else { return nil }

        // There is one menu bar window per space and each lists every item.
        // In the one on screen, an application's item is that application's
        // own button; elsewhere it is a stand-in for the whole application.
        // The window with the most real buttons is the one to use.
        let windows = AXUIElement.application(agent.processIdentifier)
            .elements(kAXWindowsAttribute)
        var best: [AXUIElement] = []
        var bestWindow: AXUIElement?
        var bestScore = -1
        for window in windows {
            AXUIElementSetMessagingTimeout(window, AXUIElement.messagingTimeout)
            let groups = window.children.filter {
                $0.string(kAXRoleAttribute) == kAXGroupRole
            }
            guard !groups.isEmpty else { continue }
            let score = groups.filter {
                $0.children.first?.string(kAXRoleAttribute) != kAXApplicationRole
            }.count
            if score > bestScore {
                best = groups
                bestWindow = window
                bestScore = score
            }
        }
        guard let bestWindow, !best.isEmpty else { return nil }
        var windowNumber: CGWindowID = 0
        let windowID =
            _AXUIElementGetWindow(bestWindow, &windowNumber) == .success ? windowNumber : nil

        let ownPID = ProcessInfo.processInfo.processIdentifier
        return best.compactMap { group -> StatusItem? in
            guard let child = group.children.first, let pid = child.pid, pid != ownPID,
                let frame = group.frame, frame.width > 0
            else { return nil }

            // Apple's own extras are menu bar items inside a hosting view.
            if pid == agent.processIdentifier {
                guard let extra = child.children.first,
                    extra.string(kAXIdentifierAttribute) != overflowIndicator
                else { return nil }
                return systemItem(extra, pid: pid, frame: frame, windowID: windowID)
            }

            let application = NSRunningApplication(processIdentifier: pid)
            let role = child.string(kAXRoleAttribute)
            let label =
                role == kAXApplicationRole
                ? nil : firstLine(child.string(kAXTitleAttribute) ?? child.string(kAXDescriptionAttribute))
            let pressable = role != kAXApplicationRole && child.actionNames.contains(kAXPressAction)
            return applicationItem(
                application, pid: pid, label: label, frame: frame, windowID: windowID,
                element: pressable ? child : group)
        }
    }

    // MARK: - Before macOS 27

    private static func readApplications() -> [StatusItem] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var items: [StatusItem] = []
        for application in NSWorkspace.shared.runningApplications {
            let pid = application.processIdentifier
            guard pid > 0, pid != ownPID,
                let bar = AXUIElement.application(pid).element("AXExtrasMenuBar")
            else { continue }
            AXUIElementSetMessagingTimeout(bar, AXUIElement.messagingTimeout)

            for extra in bar.children {
                guard let frame = extra.frame, frame.width > 0 else { continue }
                if extra.string(kAXIdentifierAttribute)?.hasPrefix("com.apple.menuextra.") == true {
                    if let item = systemItem(extra, pid: pid, frame: frame, windowID: nil) {
                        items.append(item)
                    }
                    continue
                }
                let label = firstLine(
                    extra.string(kAXTitleAttribute) ?? extra.string(kAXDescriptionAttribute))
                items.append(
                    applicationItem(
                        application, pid: pid, label: label, frame: frame, windowID: nil,
                        element: extra))
            }
        }
        return items
    }

    // MARK: - Items

    private static func systemItem(
        _ extra: AXUIElement, pid: pid_t, frame: CGRect, windowID: CGWindowID?
    ) -> StatusItem? {
        guard let identifier = extra.string(kAXIdentifierAttribute), !identifier.isEmpty
        else { return nil }
        var detail = extra.string(kAXDescriptionAttribute) ?? ""
        // The battery's description is only "Battery"; its state is its value,
        // "14%, charging". Not read for the clock, whose value changes every
        // minute.
        if identifier == batteryExtra, let state = extra.string(kAXValueAttribute) {
            detail += ", \(state)"
        }
        // "Wi-Fi, connected, 3 bars" names the item "Wi-Fi".
        let name =
            detail.split(separator: ",").first.map(String.init)
            ?? identifier.components(separatedBy: ".").last ?? identifier
        return StatusItem(
            id: identifier, name: name, detail: detail, bundleIdentifier: nil, pid: pid,
            isSystem: true, frame: frame, windowID: windowID, element: extra)
    }

    private static func applicationItem(
        _ application: NSRunningApplication?, pid: pid_t, label: String?, frame: CGRect,
        windowID: CGWindowID?,
        element: AXUIElement
    ) -> StatusItem {
        let applicationName = application?.localizedName ?? "\(pid)"
        let bundleIdentifier = application?.bundleIdentifier
        let owner = bundleIdentifier ?? applicationName
        let name = label ?? applicationName
        return StatusItem(
            id: owner,
            name: name,
            detail: name == applicationName ? name : "\(name) (\(applicationName))",
            bundleIdentifier: bundleIdentifier,
            pid: pid,
            isSystem: bundleIdentifier?.hasPrefix("com.apple.") ?? false,
            frame: frame,
            windowID: windowID,
            element: element)
    }

    /// An application with several items gets them numbered, so each can be
    /// hidden or pinned on its own.
    private static func uniqued(_ items: [StatusItem]) -> [StatusItem] {
        var seen: [String: Int] = [:]
        return items.map { item in
            let count = seen[item.id, default: 0] + 1
            seen[item.id] = count
            guard count > 1 else { return item }
            return StatusItem(
                id: "\(item.id)#\(count)", name: item.name, detail: item.detail,
                bundleIdentifier: item.bundleIdentifier, pid: item.pid, isSystem: item.isSystem,
                frame: item.frame, windowID: item.windowID, element: item.element)
        }
    }

    private static func firstLine(_ text: String?) -> String? {
        guard
            let line = text?.split(whereSeparator: \.isNewline).first?
                .trimmingCharacters(in: .whitespaces),
            !line.isEmpty
        else { return nil }
        return line
    }
}
