import AppKit
import SwiftUI

/// Root `[script]` table: settings shared by every script widget.
struct ScriptRootConfig: Decodable {
    /// `PATH` the scripts run with.
    let path: String?
}

/// One `[widgets.script.<name>]` table.
struct ScriptWidgetSettings: Equatable {
    enum Mode: String {
        /// Runs the command at start, every `interval` seconds and on its events.
        case interval
        /// Keeps the command running; every line it prints is a new document.
        case stream
    }

    static let defaultInterval: TimeInterval = 60
    static let defaultTimeout: TimeInterval = 10
    static let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    let name: String
    let command: String
    let mode: Mode
    /// 0 runs the command only at start, on its events and after clicks.
    let interval: TimeInterval
    let timeout: TimeInterval
    let events: [String]
    let path: String

    /// Nil when the table has no `command`.
    init?(name: String, config: ConfigData, root: ScriptRootConfig?) {
        guard let rawCommand = config["command"]?.stringValue?
            .trimmingCharacters(in: .whitespaces), !rawCommand.isEmpty
        else { return nil }

        self.name = name
        command =
            rawCommand.hasPrefix("~/")
            ? NSHomeDirectory() + rawCommand.dropFirst()
            : rawCommand
        mode = config["mode"]?.stringValue.flatMap(Mode.init(rawValue:)) ?? .interval
        interval = Self.seconds(config["interval"]) ?? Self.defaultInterval
        timeout = Self.seconds(config["timeout"]).flatMap { $0 > 0 ? $0 : nil } ?? Self.defaultTimeout
        events = config["events"]?.arrayValue?.compactMap(\.stringValue) ?? []
        path = root?.path ?? Self.defaultPath
    }

    private static func seconds(_ value: TOMLValue?) -> TimeInterval? {
        switch value {
        case .int(let value): TimeInterval(max(0, value))
        case .double(let value): max(0, value)
        default: nil
        }
    }

    /// `reason` is the event that started this run (`BARIK_EVENT`).
    func environment(reason: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        environment["BARIK_WIDGET"] = name
        environment["BARIK_EVENT"] = reason
        return environment
    }
}

// MARK: - Script output

/// Why a script widget shows its error state.
struct ScriptFailure: Error, Equatable {
    let message: String
    /// stderr or the offending output, for the popup.
    let detail: String
}

struct ScriptItem: Equatable, Identifiable {
    enum Style: String {
        case plain, pill
    }

    let id: String
    let icon: ScriptIcon?
    let label: String?
    let color: Color?
    let style: Style
    let tooltip: String?
    let click: String?
    let popup: [ScriptPopupRow]
}

struct ScriptPopupRow: Equatable {
    let icon: ScriptIcon?
    let label: String?
    let color: Color?
    let click: String?
}

enum ScriptOutput {
    /// Accepts one item (`{"label": ...}`), `{"items": [...]}` or a bare
    /// array of items. Empty output means no items.
    static func parse(_ data: Data) throws -> [ScriptItem] {
        let isBlank = data.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        if isBlank { return [] }

        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ScriptFailure(
                message: "Output is not valid JSON",
                detail: String(decoding: data.prefix(1000), as: UTF8.self))
        }

        let objects: [Any]
        if let object = json as? [String: Any] {
            if let items = object["items"] {
                guard let items = items as? [Any] else {
                    throw ScriptFailure(message: "\"items\" is not an array", detail: "\(items)")
                }
                objects = items
            } else {
                objects = [object]
            }
        } else if let array = json as? [Any] {
            objects = array
        } else {
            throw ScriptFailure(
                message: "Output is not a JSON object or array",
                detail: String(decoding: data.prefix(1000), as: UTF8.self))
        }

        var seen = Set<String>()
        var items: [ScriptItem] = []
        for (index, object) in objects.enumerated() {
            guard let object = object as? [String: Any] else {
                throw ScriptFailure(message: "Item \(index) is not a JSON object", detail: "\(object)")
            }
            var id = string(object["id"]) ?? "item-\(index)"
            if seen.contains(id) { id += "#\(index)" }
            seen.insert(id)

            let icon = string(object["icon"]).flatMap(ScriptIcon.init)
            let label = string(object["label"])
            guard icon != nil || label != nil else { continue }

            items.append(
                ScriptItem(
                    id: id,
                    icon: icon,
                    label: label,
                    color: string(object["color"]).flatMap(scriptColor),
                    style: string(object["style"]).flatMap(ScriptItem.Style.init(rawValue:)) ?? .plain,
                    tooltip: string(object["tooltip"]),
                    click: string(object["click"]),
                    popup: (object["popup"] as? [Any] ?? []).compactMap(popupRow)))
        }
        return items
    }

    private static func popupRow(_ value: Any) -> ScriptPopupRow? {
        if let label = string(value) {
            return ScriptPopupRow(icon: nil, label: label, color: nil, click: nil)
        }
        guard let object = value as? [String: Any] else { return nil }
        let row = ScriptPopupRow(
            icon: string(object["icon"]).flatMap(ScriptIcon.init),
            label: string(object["label"]),
            color: string(object["color"]).flatMap(scriptColor),
            click: string(object["click"]))
        return row.icon != nil || row.label != nil ? row : nil
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let string as String: string.isEmpty ? nil : string
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }
}

/// `sf:<symbol>`, `text:<characters>`, `app:<bundle id>`, or a bare value:
/// an SF Symbol name when one exists, otherwise text (emoji).
enum ScriptIcon: Equatable {
    case symbol(String)
    case text(String)
    case app(bundleID: String)

    init?(_ raw: String) {
        if let colon = raw.firstIndex(of: ":") {
            let value = String(raw[raw.index(after: colon)...])
            switch raw[..<colon] {
            case "sf":
                guard !value.isEmpty else { return nil }
                self = .symbol(value)
                return
            case "text":
                guard !value.isEmpty else { return nil }
                self = .text(value)
                return
            case "app":
                guard !value.isEmpty else { return nil }
                self = .app(bundleID: value)
                return
            default:
                break
            }
        }
        self =
            NSImage(systemSymbolName: raw, accessibilityDescription: nil) != nil
            ? .symbol(raw)
            : .text(raw)
    }
}

/// A color name (`red`, `accent`, `secondary`, ...) or `#rgb`, `#rrggbb`, `#rrggbbaa`.
func scriptColor(_ raw: String) -> Color? {
    switch raw.lowercased() {
    case "accent": return .accentColor
    case "primary": return .primary
    case "secondary": return .secondary
    case "red": return .red
    case "orange": return .orange
    case "yellow": return .yellow
    case "green": return .green
    case "mint": return .mint
    case "teal": return .teal
    case "cyan": return .cyan
    case "blue": return .blue
    case "indigo": return .indigo
    case "purple": return .purple
    case "pink": return .pink
    case "brown": return .brown
    case "gray", "grey": return .gray
    case "white": return .white
    case "black": return .black
    default: break
    }

    guard raw.hasPrefix("#") else { return nil }
    var hex = String(raw.dropFirst())
    if hex.count == 3 {
        hex = hex.map { "\($0)\($0)" }.joined()
    }
    guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
    let rgba = hex.count == 6 ? value << 8 | 0xFF : value
    return Color(
        .sRGB,
        red: Double((rgba >> 24) & 0xFF) / 255,
        green: Double((rgba >> 16) & 0xFF) / 255,
        blue: Double((rgba >> 8) & 0xFF) / 255,
        opacity: Double(rgba & 0xFF) / 255)
}
