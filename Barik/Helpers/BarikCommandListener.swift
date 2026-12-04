import Foundation

/// Commands sent by the `barik` CLI (`scripts/barik`) as distributed
/// notifications; the notification object carries the argument.
final class BarikCommandListener: NSObject {
    static let shared = BarikCommandListener()

    /// Object: the event name.
    static let trigger = Notification.Name("com.barik.trigger")
    static let reload = Notification.Name("com.barik.reload")
    /// Object: "on", "off" or "toggle".
    static let zen = Notification.Name("com.barik.zen")
    static let notificationCenter = Notification.Name("com.barik.notification-center")

    func start() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            self, selector: #selector(didReceiveTrigger(_:)),
            name: Self.trigger, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(
            self, selector: #selector(didReceiveReload(_:)),
            name: Self.reload, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(
            self, selector: #selector(didReceiveZen(_:)),
            name: Self.zen, object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(
            self, selector: #selector(didReceiveNotificationCenter(_:)),
            name: Self.notificationCenter, object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func didReceiveTrigger(_ notification: Notification) {
        guard let event = notification.object as? String, !event.isEmpty else { return }
        ScriptWidgetManager.shared.trigger(event)
    }

    @objc private func didReceiveReload(_ notification: Notification) {
        ConfigManager.shared.reloadConfig()
    }

    @objc private func didReceiveZen(_ notification: Notification) {
        switch notification.object as? String {
        case "on": ZenMode.shared.set(true)
        case "off": ZenMode.shared.set(false)
        default: ZenMode.shared.toggle()
        }
    }

    @objc private func didReceiveNotificationCenter(_ notification: Notification) {
        SystemUIHelper.openNotificationCenter()
    }
}
