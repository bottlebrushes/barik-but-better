import SwiftUI

/// A « chevron that opens the system menu bar's status items in a tray under
/// it, like macOS's own hidden menu bar items.
///
/// Pinned items stay in the bar all the time. Clicking an item opens its real
/// menu. Drag an item from the tray up into the bar to pin it, and down out of
/// the bar or onto the chevron to put it back; right-click an item to do the
/// same or hide it, or the chevron to bring hidden items back.
struct StatusItemsWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }

    private var showSystemItems: Bool { config["show-system-items"]?.boolValue ?? true }
    private var iconSize: CGFloat { CGFloat(config["icon-size"]?.intValue ?? 16) }

    @ObservedObject private var manager = StatusItemsManager.shared
    @ObservedObject private var permission = AccessibilityPermission.shared
    @ObservedObject private var configManager = ConfigManager.shared
    @State private var rect: CGRect = .zero
    /// The pinned item being dragged, and how far.
    @State private var draggedID: String?
    @State private var dragOffset: CGSize = .zero

    private var shownItems: [StatusItem] {
        let covered = WidgetCoveredItems(configManager.config)
        return manager.items.filter {
            (showSystemItems || !$0.isSystem) && !manager.hidden.contains($0.id)
                && !covered.contains($0)
        }
    }

    private var pinnedItems: [StatusItem] {
        shownItems.filter { manager.pinned.contains($0.id) }
    }

    var body: some View {
        HStack(spacing: 8) {
            if permission.isTrusted {
                ForEach(pinnedItems) { item in
                    itemView(item)
                }
            }
            chevron
        }
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect = $0 }
        .animation(.smooth(duration: 0.2), value: shownItems.map(\.id))
        .onAppear {
            permission.requestOnce()
            manager.start()
        }
    }

    private func itemView(_ item: StatusItem) -> some View {
        let isDragged = draggedID == item.id
        return StatusItemIconView(item: item, size: iconSize)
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
            .offset(isDragged ? dragOffset : .zero)
            .opacity(isDragged ? 0.7 : 1)
            .zIndex(isDragged ? 1 : 0)
            .onTapGesture { manager.press(item, under: manager.itemFrames[item.id] ?? rect) }
            .gesture(unpinGesture(item))
            .contextMenu {
                Button("Move to Tray") { manager.setPinned(false, item.id) }
                Button("Hide") { manager.setHidden(true, item.id) }
            }
            .transition(.blurReplace)
    }

    /// Dropped below the bar or onto the chevron, a pinned item goes back to
    /// the tray; anywhere else it springs back.
    private func unpinGesture(_ item: StatusItem) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                draggedID = item.id
                dragOffset = value.translation
            }
            .onEnded { value in
                let onChevron =
                    manager.chevronFrame?.insetBy(dx: -6, dy: 0).contains(value.location) ?? false
                if value.location.y > rect.maxY + 6 || onChevron {
                    manager.setPinned(false, item.id)
                }
                withAnimation(.smooth(duration: 0.2)) {
                    draggedID = nil
                    dragOffset = .zero
                }
            }
    }

    private var chevron: some View {
        Image(systemName: permission.isTrusted ? "chevron.left.2" : "lock.fill")
        .font(.system(size: 12, weight: .semibold))
        .frame(width: 18)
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
            manager.refresh()
            let iconSize = iconSize
            let showSystemItems = showSystemItems
            MenuBarPopup.show(rect: rect, id: "statusitems") {
                StatusItemsTray(iconSize: iconSize, showSystemItems: showSystemItems)
            }
        }
    }
}

/// The status items that are neither pinned nor hidden, in rows of up to
/// eight, sized to fit them.
private struct StatusItemsTray: View {
    let iconSize: CGFloat
    let showSystemItems: Bool

    @ObservedObject private var manager = StatusItemsManager.shared
    @ObservedObject private var configManager = ConfigManager.shared

    private static let columns = 8

    private var items: [StatusItem] {
        let covered = WidgetCoveredItems(configManager.config)
        return manager.items.filter {
            (showSystemItems || !$0.isSystem) && !manager.hidden.contains($0.id)
                && !manager.pinned.contains($0.id) && !covered.contains($0)
        }
    }

    private var rows: [[StatusItem]] {
        stride(from: 0, to: items.count, by: Self.columns).map {
            Array(items[$0..<min($0 + Self.columns, items.count)])
        }
    }

    var body: some View {
        Group {
            if items.isEmpty {
                Text("No menu bar items")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.indices, id: \.self) { index in
                        HStack(spacing: 4) {
                            ForEach(rows[index]) { item in
                                StatusItemTrayButton(item: item, iconSize: iconSize)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .fixedSize()
    }
}

/// macOS's own items that a Barik widget in the bar already shows (Wi-Fi,
/// battery, sound, Control Center and Focus, clock, Now Playing), left out of
/// the tray and the bar so each shows once, as the widget. The widget can open
/// the same panel (`click-action = "system"`).
private struct WidgetCoveredItems {
    private static let widgetForExtra = [
        "wifi": "default.network",
        "battery": "default.battery",
        "sound": "default.volume",
        "controlcenter": "default.controlcenter",
        "focusmode": "default.controlcenter",
        "clock": "default.time",
        "now-playing": "default.nowplaying",
        "nowplaying": "default.nowplaying",
    ]

    private let displayedWidgets: Set<String>

    init(_ config: Config) {
        displayedWidgets = Set(config.rootToml.widgets.displayed.map(\.id))
    }

    func contains(_ item: StatusItem) -> Bool {
        guard item.isSystem,
            let extra = item.id.components(separatedBy: ".").last?.lowercased(),
            let widget = Self.widgetForExtra[extra]
        else { return false }
        return displayedWidgets.contains(widget)
    }
}

private struct StatusItemTrayButton: View {
    let item: StatusItem
    let iconSize: CGFloat

    @ObservedObject private var manager = StatusItemsManager.shared
    @State private var isHovered = false
    @State private var dragOffset: CGSize = .zero
    /// Where the button is, so the item's popover opens under it.
    @State private var frame: CGRect = .zero

    var body: some View {
        StatusItemIconView(item: item, size: iconSize)
            .padding(.horizontal, 7)
            .frame(minWidth: iconSize + 14, minHeight: iconSize + 14)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(isHovered && dragOffset == .zero ? 0.18 : 0))
            )
            .contentShape(Rectangle())
            .help(item.detail)
            .onHover { isHovered = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .offset(dragOffset)
            .zIndex(dragOffset == .zero ? 0 : 1)
            .onTapGesture {
                // The tray stays open, under the item's own popup.
                MenuBarPopup.isHeldOpen = true
                manager.press(item, under: frame) { MenuBarPopup.isHeldOpen = false }
            }
            .gesture(pinGesture)
            .contextMenu {
                Button("Pin to Bar") { manager.setPinned(true, item.id) }
                Button("Hide") { manager.setHidden(true, item.id) }
            }
    }

    /// Dropped on the bar, the item is pinned there; anywhere else it springs
    /// back. The tray's window spans the screen with the bar's origin, so
    /// global coordinates are the bar's.
    private var pinGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { dragOffset = $0.translation }
            .onEnded { value in
                let barHeight = ConfigManager.shared.config.experimental.foreground.resolveHeight()
                if value.location.y <= barHeight {
                    manager.setPinned(true, item.id)
                }
                withAnimation(.smooth(duration: 0.2)) { dragOffset = .zero }
            }
    }
}

/// An item's icon: the real one the menu bar draws, once captured (see
/// `StatusItemImages`), else a symbol for macOS's own extras or the owning
/// application's icon. Status items publish no image through Accessibility.
private struct StatusItemIconView: View {
    let item: StatusItem
    let size: CGFloat

    @ObservedObject private var images = StatusItemImages.shared

    var body: some View {
        if let icon = images.icons[item.id] {
            StatusItemIconImage(icon: icon)
        } else if let symbol = StatusItemIcons.symbol(for: item) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.85))
                .frame(width: size, height: size)
        } else if let icon = StatusItemIcons.applicationIcon(for: item) {
            // Grayscale, like the system menu bar's monochrome items.
            Image(nsImage: icon)
                .resizable()
                .grayscale(1)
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
        "focusmode": "moon",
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
