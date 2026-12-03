import Foundation
import SwiftUI

/// `[zen]` in the config: the widgets zen mode takes off the bar.
///
/// ```toml
/// [zen]
/// hide = ["default.weather", "script.uptime"]
/// ```
struct ZenConfig: Decodable {
    let hide: [String]

    init() {
        self.hide = []
    }

    enum CodingKeys: String, CodingKey {
        case hide
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hide = try container.decodeIfPresent([String].self, forKey: .hide) ?? []
    }
}

/// Zen mode on or off. Toggled by `barik zen [on|off]` and the bar's
/// context menu; the state survives restarts.
final class ZenMode: ObservableObject {
    static let shared = ZenMode()
    private static let defaultsKey = "zenMode"

    @Published private(set) var isOn = UserDefaults.standard.bool(forKey: defaultsKey)

    private init() {}

    func set(_ on: Bool) {
        guard on != isOn else { return }
        withAnimation(.smooth(duration: 0.3)) { isOn = on }
        UserDefaults.standard.set(on, forKey: Self.defaultsKey)
    }

    func toggle() {
        set(!isOn)
    }

    /// Whether the widget with this id is off the bar right now.
    func hides(_ widgetId: String, in config: Config) -> Bool {
        isOn && config.zen.hide.contains(widgetId)
    }
}
