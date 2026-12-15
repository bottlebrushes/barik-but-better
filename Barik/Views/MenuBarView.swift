import SwiftUI
import UniformTypeIdentifiers

struct MenuBarView: View {
    @ObservedObject var configManager = ConfigManager.shared
    @ObservedObject private var zenMode = ZenMode.shared
    @State private var widgetItems: [TomlWidgetItem] = []
    @State private var draggingItem: TomlWidgetItem?
    @State private var notch: BarNotch?
    @State private var overflow = MenuBarOverflow()
    @ObservedObject private var banners = NotificationBanners.shared

    private var displayedFingerprint: String {
        configManager.config.rootToml.widgets.displayed
            .map { $0.id }
            .joined(separator: "|")
    }

    var body: some View {
        let theme: ColorScheme? =
            switch configManager.config.rootToml.theme {
            case "dark":
                .dark
            case "light":
                .light
            default:
                .none
            }

        GeometryReader { geometry in
            MenuBarLayout(
                originX: geometry.frame(in: .global).minX,
                notch: notch,
                spacing: configManager.config.experimental.foreground.spacing,
                overflow: overflow,
                onOverflowChange: { overflow = $0 }
            ) {
                Color.clear
                    .frame(width: 1)
                    .onDrop(
                        of: [UTType.text],
                        delegate: EdgeDropDelegate(
                            targetIndex: 0,
                            items: $widgetItems,
                            draggingItem: $draggingItem,
                            onReorderComplete: persistWidgetOrder
                        )
                    )
                    .menuBarItemRole(MenuBarItemRole(kind: .widget, pinned: true))

                ForEach(
                    widgetItems.filter { !zenMode.hides($0.id, in: configManager.config) },
                    id: \.instanceID
                ) { item in
                    buildView(for: item)
                        .opacity(draggingItem?.instanceID == item.instanceID ? 0.5 : 1.0)
                        .onDrag {
                            draggingItem = item
                            endDragWhenMouseReleased()
                            return NSItemProvider(object: item.instanceID.uuidString as NSString)
                        }
                        .onDrop(
                            of: [UTType.text],
                            delegate: WidgetDropDelegate(
                                item: item,
                                items: $widgetItems,
                                draggingItem: $draggingItem,
                                onReorderComplete: persistWidgetOrder
                            )
                        )
                        .menuBarItemRole(layoutRole(for: item))
                        // The app menus fade in over the spaces: they have to
                        // be above them to take the pointer there.
                        .zIndex(normalizedWidgetID(item.id) == "default.appmenus" ? 2 : 0)
                }

                overflowWidget(for: .left)
                overflowWidget(for: .right)

                if !widgetItems.contains(where: { $0.id == "system-banner" }) {
                    SystemBannerWidget(withLeftPadding: true)
                        .menuBarItemRole(MenuBarItemRole(kind: .trailingAttachment, pinned: true))
                }
            }
            .environment(\.barNotch, notch)
        }
        .background(BarScreenReader { notch = BarNotch(screen: $0) })
        .foregroundStyle(Color.foregroundOutside)
        .frame(height: max(configManager.config.experimental.foreground.resolveHeight(), 1.0))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, configManager.config.experimental.foreground.horizontalPadding)
        .background(.black.opacity(0.001))
        // Notification banners show over the bar: it leaves a hole the shape
        // of each banner. (Its dismiss button, past the corner, shows once the
        // pointer reaches the banner and the bar drops below it.)
        .mask {
            GeometryReader { geometry in
                let origin = geometry.frame(in: .global).origin
                ZStack {
                    Rectangle()
                    ForEach(Array(banners.frames.enumerated()), id: \.offset) { _, banner in
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .frame(width: banner.width, height: banner.height)
                            .position(x: banner.midX - origin.x, y: banner.midY - origin.y)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: banners.frames)
        .preferredColorScheme(theme)
        .onAppear {
            widgetItems = configManager.config.rootToml.widgets.displayed
        }
        .onChange(of: displayedFingerprint) {
            if draggingItem == nil {
                widgetItems = configManager.config.rootToml.widgets.displayed
            }
        }
    }

    private func persistWidgetOrder() {
        configManager.updateDisplayedWidgets(widgetItems)
    }

    /// A drag dropped outside every widget gets no `performDrop`, which would
    /// leave the dragged widget dimmed and hold back config reloads. Ends the
    /// drag once the mouse button is up, keeping the order it showed.
    private func endDragWhenMouseReleased() {
        // Timers in the default run loop mode wait out the drag session.
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            guard draggingItem != nil else { return }
            draggingItem = nil
            persistWidgetOrder()
        }
    }

    private func overflowWidget(for side: MenuBarOverflow.Side) -> some View {
        let hiddenIDs = overflow[side]
        return OverflowWidget(
            side: side,
            items: widgetItems.filter { hiddenIDs.contains($0.instanceID) },
            hostedView: { AnyView(buildView(for: $0)) }
        )
        .menuBarItemRole(MenuBarItemRole(kind: .overflowPill, side: side))
    }

    private func layoutRole(for item: TomlWidgetItem) -> MenuBarItemRole {
        switch normalizedWidgetID(item.id) {
        case "spacer":
            MenuBarItemRole(kind: .spacer)
        case "notch":
            MenuBarItemRole(kind: .notch)
        case "divider":
            MenuBarItemRole(kind: .widget)
        case "default.spaces":
            MenuBarItemRole(kind: .widget, pinned: true, compressible: true)
        // The app menus hand over to the spaces rather than overflow: their
        // titles only show while the spaces step aside.
        case "system-banner", "default.appmenus":
            MenuBarItemRole(kind: .widget, pinned: true)
        // The next event's title shortens before other widgets overflow.
        case "default.time":
            MenuBarItemRole(kind: .widget, truncatesFirst: true, overflowID: item.instanceID)
        default:
            MenuBarItemRole(kind: .widget, overflowID: item.instanceID)
        }
    }

    @ViewBuilder
    private func buildView(for item: TomlWidgetItem) -> some View {
        let widgetID = normalizedWidgetID(item.id)
        let config = ConfigProvider(
            config: configManager.globalWidgetConfig(for: widgetID).merging(item.inlineParams) { _, inline in inline })

        switch widgetID {
        case "default.spaces":
            SpacesWidget().environmentObject(config)

        case "default.network":
            NetworkWidget().environmentObject(config)

        case "default.volume":
            VolumeWidget().environmentObject(config)

        case "default.battery":
            BatteryWidget().environmentObject(config)

        case "default.time":
            TimeWidget()
                .environmentObject(config)

        case "default.nextmeeting":
            NextMeetingWidget()
                .environmentObject(config)

        case "default.nowplaying", "default.spotify":
            NowPlayingWidget()
                .environmentObject(config)

        case "default.weather":
            WeatherWidget()
                .environmentObject(config)

        case "default.controlcenter":
            ControlCenterWidget()

        case "default.claude-usage":
            ClaudeUsageWidget()
                .environmentObject(config)

        case "default.codex-usage":
            CodexUsageWidget()
                .environmentObject(config)

        case "default.pomodoro":
            PomodoroWidget()
                .environmentObject(config)

        case "default.countdown":
            CountdownWidget()
                .environmentObject(config)

        case "default.caffeinate":
            CaffeinateWidget()
                .environmentObject(config)

        case "default.cpu":
            CPUWidget()
                .environmentObject(config)

        case "default.ram":
            RAMWidget()
                .environmentObject(config)

        case "default.netspeed":
            NetSpeedWidget()
                .environmentObject(config)

        case "default.appmenus":
            AppMenusWidget()
                .environmentObject(config)

        case "default.statusitems":
            StatusItemsWidget()
                .environmentObject(config)

        case "spacer":
            // Sized by `MenuBarLayout`.
            Spacer(minLength: 0)

        case "notch":
            NotchWidget()

        case "divider":
            Rectangle()
                .fill(Color.active)
                .frame(width: 2, height: 15)
                .clipShape(Capsule())

        case "system-banner":
            SystemBannerWidget()

        case _ where widgetID.hasPrefix(ScriptWidgetManager.idPrefix):
            ScriptWidget(
                model: ScriptWidgetManager.shared.model(
                    named: String(item.id.dropFirst(ScriptWidgetManager.idPrefix.count))))

        default:
            Text("?\(widgetID)?").foregroundColor(.red)
        }
    }

    private func normalizedWidgetID(_ rawValue: String) -> String {
        return String(
            rawValue.unicodeScalars.filter { scalar in
                CharacterSet.alphanumerics.contains(scalar)
                    || scalar == "."
                    || scalar == "-"
                    || scalar == "_"
            }
        )
    }
}

struct EdgeDropDelegate: DropDelegate {
    let targetIndex: Int
    @Binding var items: [TomlWidgetItem]
    @Binding var draggingItem: TomlWidgetItem?
    let onReorderComplete: () -> Void

    func performDrop(info: DropInfo) -> Bool {
        draggingItem = nil
        onReorderComplete()
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingItem,
              let fromIndex = items.firstIndex(where: { $0.instanceID == dragging.instanceID }),
              fromIndex != targetIndex
        else { return }

        withAnimation(.smooth(duration: 0.2)) {
            items.move(
                fromOffsets: IndexSet(integer: fromIndex),
                toOffset: targetIndex
            )
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingItem != nil
    }
}

struct WidgetDropDelegate: DropDelegate {
    let item: TomlWidgetItem
    @Binding var items: [TomlWidgetItem]
    @Binding var draggingItem: TomlWidgetItem?
    let onReorderComplete: () -> Void

    func performDrop(info: DropInfo) -> Bool {
        draggingItem = nil
        onReorderComplete()
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingItem,
              dragging.instanceID != item.instanceID,
              let fromIndex = items.firstIndex(where: { $0.instanceID == dragging.instanceID }),
              let toIndex = items.firstIndex(where: { $0.instanceID == item.instanceID })
        else { return }

        withAnimation(.smooth(duration: 0.2)) {
            items.move(
                fromOffsets: IndexSet(integer: fromIndex),
                toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
            )
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggingItem != nil
    }
}
