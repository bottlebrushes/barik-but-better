import AppKit
import SwiftUI

/// macOS's Control Center icon; clicking it opens Control Center itself under
/// the bar. Stands in for the Control Center item in the system menu bar, which
/// the status items tray then leaves out.
///
/// While a Focus such as Do Not Disturb is on, the Focus icon shows before it,
/// as in the system menu bar, and opens the Focus panel.
struct ControlCenterWidget: View {
    @ObservedObject private var focus = FocusIndicator.shared
    @State private var rect: CGRect = .zero
    @State private var focusRect: CGRect = .zero

    var body: some View {
        HStack(spacing: 12) {
            if focus.isActive {
                SystemMenuBarIcon(extra: SystemMenuExtras.Item.focus.rawValue) {
                    Image(systemName: "moon.fill")
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    focusRect = $0
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    SystemMenuExtras.open([.focus], under: focusRect) {}
                }
                .transition(.opacity)
            }
            SystemMenuBarIcon(extra: "controlcenter") {
                Image(systemName: "switch.2")
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect = $0 }
            .contentShape(Rectangle())
            .onTapGesture {
                SystemMenuExtras.open([.controlCenter], under: rect) {}
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focus.isActive)
        .font(.system(size: 15))
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .onAppear { focus.start() }
    }
}

/// Whether the system menu bar shows its Focus item, which macOS adds while a
/// Focus is on (unless it is set to show always or never). Read every couple
/// of seconds from the system's own extras, a single small Accessibility
/// read, so the icon follows a Focus turning on or off promptly. Main thread
/// only.
final class FocusIndicator: ObservableObject {
    static let shared = FocusIndicator()

    /// Whether the Focus item is in the menu bar.
    @Published private(set) var isActive = false

    private static let identifier = "com.apple.menuextra.\(SystemMenuExtras.Item.focus.rawValue)"
    private let readQueue = DispatchQueue(label: "Barik.FocusIndicator", qos: .utility)
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        update()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func update() {
        guard AccessibilityPermission.shared.isTrusted else { return }
        readQueue.async { [weak self] in
            let isActive = Self.read()
            DispatchQueue.main.async {
                guard let self, isActive != self.isActive else { return }
                self.isActive = isActive
                // The status items, and with them the captured icons, then
                // pick up the item appearing or going.
                StatusItemsManager.shared.refresh()
            }
        }
    }

    /// From macOS 27 MenuBarAgent draws the system's items; Control Center
    /// did before.
    private static func read() -> Bool {
        for bundleID in ["com.apple.MenuBarAgent", "com.apple.controlcenter"] {
            guard
                let owner = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .first
            else { continue }
            let application = AXUIElement.application(owner.processIdentifier)
            guard let extras = application.element("AXExtrasMenuBar") else { continue }
            AXUIElementSetMessagingTimeout(extras, AXUIElement.messagingTimeout)
            return containsFocusItem(extras, depth: 0)
        }
        return false
    }

    /// Extras sit directly in the extras bar, or in a group there.
    private static func containsFocusItem(_ element: AXUIElement, depth: Int) -> Bool {
        element.children.contains { child in
            child.string(kAXIdentifierAttribute) == identifier
                || (depth < 2 && containsFocusItem(child, depth: depth + 1))
        }
    }
}
