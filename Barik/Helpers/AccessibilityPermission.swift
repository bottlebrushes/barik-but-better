import AppKit

/// Accessibility trust, shared by the widgets that read other applications
/// through the Accessibility API.
final class AccessibilityPermission: ObservableObject {
    static let shared = AccessibilityPermission()

    @Published private(set) var isTrusted = SystemUIHelper.isAccessibilityTrusted

    private var hasPrompted = false
    private var pollTimer: Timer?

    private init() {
        startPollingIfNeeded()
    }

    /// Shows the system prompt the first time a widget needs the permission,
    /// and never again during this launch.
    func requestOnce() {
        guard !isTrusted, !hasPrompted else { return }
        hasPrompted = true
        isTrusted = SystemUIHelper.checkAccessibilityPermissions()
    }

    /// Opens the Accessibility pane of System Settings, for an explicit click
    /// on a widget that is waiting for the permission.
    func openSettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Granting happens in System Settings and posts no notification, so the
    /// state is polled, but only while the permission is missing.
    private func startPollingIfNeeded() {
        guard !isTrusted, pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) {
            [weak self] timer in
            guard let self, SystemUIHelper.isAccessibilityTrusted else { return }
            timer.invalidate()
            self.pollTimer = nil
            self.isTrusted = true
        }
    }
}
