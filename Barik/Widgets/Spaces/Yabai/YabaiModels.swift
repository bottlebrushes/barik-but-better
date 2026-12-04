import AppKit

struct YabaiWindow: WindowModel {
    let id: Int
    let title: String
    let appName: String?
    let isFocused: Bool
    let stackIndex: Int
    var appIcon: NSImage?
    let isHidden: Bool
    let isFloating: Bool
    let isSticky: Bool
    let isVisible: Bool
    let isMinimized: Bool
    let spaceId: Int
    /// False for a window its app closed but keeps alive (WhatsApp,
    /// Bitwarden): yabai still lists it, but it cannot be focused.
    let hasAXReference: Bool
    let pid: pid_t?

    enum CodingKeys: String, CodingKey {
        case id
        case spaceId = "space"
        case title
        case appName = "app"
        case isFocused = "has-focus"
        case stackIndex = "stack-index"
        case isHidden = "is-hidden"
        case isFloating = "is-floating"
        case isSticky = "is-sticky"
        case isVisible = "is-visible"
        case isMinimized = "is-minimized"
        case hasAXReference = "has-ax-reference"
        case pid
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        spaceId = try container.decode(Int.self, forKey: .spaceId)
        title =
            try container.decodeIfPresent(String.self, forKey: .title)
            ?? "Unnamed"
        appName = try container.decodeIfPresent(String.self, forKey: .appName)
        isFocused = try container.decode(Bool.self, forKey: .isFocused)
        stackIndex =
            try container.decodeIfPresent(Int.self, forKey: .stackIndex) ?? 0
        isHidden = try container.decode(Bool.self, forKey: .isHidden)
        isFloating = try container.decode(Bool.self, forKey: .isFloating)
        isSticky = try container.decode(Bool.self, forKey: .isSticky)
        isVisible = try container.decode(Bool.self, forKey: .isVisible)
        isMinimized = try container.decode(Bool.self, forKey: .isMinimized)
        hasAXReference =
            try container.decodeIfPresent(Bool.self, forKey: .hasAXReference) ?? true
        pid = try container.decodeIfPresent(pid_t.self, forKey: .pid)
        // yabai's app name can differ from the app's localized name (WhatsApp's
        // carries a left-to-right mark), so find the icon by process.
        if let pid {
            appIcon = IconCache.shared.icon(forProcess: pid)
        }
    }
}

struct YabaiSpace: SpaceModel {
    typealias WindowType = YabaiWindow
    let id: Int
    var isFocused: Bool
    let isVisible: Bool
    let isNativeFullscreen: Bool
    var windows: [YabaiWindow] = []

    enum CodingKeys: String, CodingKey {
        case id = "index"
        case isFocused = "has-focus"
        case isVisible = "is-visible"
        case isNativeFullscreen = "is-native-fullscreen"
    }
}
