import SwiftUI

/// A chevron that brings the system menu bar's status items into the bar.
///
/// Clicking the chevron shows every item that is not hidden; pinned items stay
/// in the bar all the time. Clicking an item opens its real menu. Right-click
/// an item to pin or hide it, or the chevron to bring hidden items back.
struct StatusItemsWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }

    private var showSystemItems: Bool { config["show-system-items"]?.boolValue ?? true }
    private var iconSize: CGFloat { CGFloat(config["icon-size"]?.intValue ?? 16) }

    @ObservedObject private var manager = StatusItemsManager.shared
    @ObservedObject private var permission = AccessibilityPermission.shared
    @State private var isExpanded = false

    private var shownItems: [StatusItem] {
        manager.items.filter {
            (showSystemItems || !$0.isSystem) && !manager.hidden.contains($0.id)
        }
    }

    private var pinnedItems: [StatusItem] {
        shownItems.filter { manager.pinned.contains($0.id) }
    }

    private var otherItems: [StatusItem] {
        shownItems.filter { !manager.pinned.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 8) {
            if permission.isTrusted {
                if isExpanded {
                    ForEach(otherItems) { item in
                        itemView(item)
                    }
                }
                ForEach(pinnedItems) { item in
                    itemView(item)
                }
            }
            chevron
        }
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .animation(.smooth(duration: 0.2), value: isExpanded)
        .animation(.smooth(duration: 0.2), value: shownItems.map(\.id))
        .onAppear {
            permission.requestOnce()
            manager.start()
        }
    }

    private func itemView(_ item: StatusItem) -> some View {
        StatusItemIconView(item: item, size: iconSize)
            .help(item.detail)
            .contentShape(Rectangle())
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { manager.itemFrames[item.id] = geometry.frame(in: .global) }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in
                            manager.itemFrames[item.id] = frame
                        }
                }
            )
            .onDisappear { manager.itemFrames[item.id] = nil }
            .onTapGesture {
                manager.press(item)
                if !manager.pinned.contains(item.id) {
                    isExpanded = false
                }
            }
            .transition(.blurReplace)
    }

    private var chevron: some View {
        Image(
            systemName: !permission.isTrusted
                ? "lock.fill" : isExpanded ? "chevron.right" : "chevron.left"
        )
        .font(.system(size: 12, weight: .semibold))
        .frame(width: 14)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear { manager.chevronFrame = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { _, frame in
                        manager.chevronFrame = frame
                    }
            }
        )
        .onDisappear { manager.chevronFrame = nil }
        .help(
            permission.isTrusted
                ? "Menu bar items" : "Barik needs Accessibility access to show menu bar items"
        )
        .onTapGesture {
            guard permission.isTrusted else {
                permission.openSettings()
                return
            }
            if !isExpanded { manager.refresh() }
            isExpanded.toggle()
        }
    }
}

/// An item's icon: a symbol for macOS's own extras, the owning application's
/// icon for everything else. Status items publish no image through
/// Accessibility, and capturing the real one would need Screen Recording.
private struct StatusItemIconView: View {
    let item: StatusItem
    let size: CGFloat

    var body: some View {
        if let symbol = StatusItemIcons.symbol(for: item) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.85))
                .frame(width: size, height: size)
        } else if let icon = StatusItemIcons.applicationIcon(for: item) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.85))
                .frame(width: size, height: size)
        }
    }
}

private enum StatusItemIcons {
    /// Symbols for macOS's own extras, keyed by the end of the extra's
    /// identifier, or by name for the few that other system processes own.
    private static let symbols: [String: String] = [
        "battery": "battery.100",
        "wifi": "wifi",
        "controlcenter": "switch.2",
        "clock": "clock",
        "now-playing": "play.circle",
        "nowplaying": "play.circle",
        "sound": "speaker.wave.2",
        "focusmodes": "moon",
        "display": "sun.max",
        "screenmirroring": "rectangle.on.rectangle",
        "textinput": "keyboard",
        "timemachine": "clock.arrow.circlepath",
        "vpn": "network",
        "user": "person.crop.circle",
        "accessibility": "accessibility",
        "airdrop": "dot.radiowaves.up.forward",
        "bluetooth": "dot.radiowaves.left.and.right",
        "spotlight": "magnifyingglass",
        "siri": "waveform.circle",
    ]

    static func symbol(for item: StatusItem) -> String? {
        guard item.isSystem else { return nil }
        let keys = [
            item.id.components(separatedBy: ".").last?.lowercased(),
            item.name.lowercased(),
        ]
        for key in keys.compactMap({ $0 }) {
            if let symbol = symbols[key],
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
            {
                return symbol
            }
        }
        return nil
    }

    private static let cache = NSCache<NSString, NSImage>()

    /// The owner's icon, drawn once into a plain bitmap. Handed straight to
    /// SwiftUI at this size, an application icon's many representations can
    /// draw as a smear.
    static func applicationIcon(for item: StatusItem) -> NSImage? {
        guard let application = NSRunningApplication(processIdentifier: item.pid) else {
            return nil
        }
        let key = (application.bundleURL?.path ?? "\(item.pid)") as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let icon = application.icon else { return nil }

        let size = NSSize(width: 64, height: 64)
        let flat = NSImage(size: size, flipped: false) { rect in
            icon.draw(in: rect)
            return true
        }
        guard let tiff = flat.tiffRepresentation, let bitmap = NSImage(data: tiff) else {
            return icon
        }
        bitmap.size = size
        cache.setObject(bitmap, forKey: key)
        return bitmap
    }
}
