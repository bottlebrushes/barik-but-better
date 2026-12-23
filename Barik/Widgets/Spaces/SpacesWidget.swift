import SwiftUI

private struct ExpandedGroupedApp: Equatable {
    let spaceID: String
    let appName: String
}

/// How large the spaces are drawn: the regular metrics times `scale`. The
/// widget uses the largest scale whose row fits the width the bar offers it,
/// e.g. the room left of the notch.
private struct SpacesDensity {
    let spaceSpacing: CGFloat
    let edgePadding: CGFloat
    let keyFont: Font
    let keyMinWidth: CGFloat
    let keyGap: CGFloat
    let iconSize: CGFloat
    let iconPadding: CGFloat

    init(scale: CGFloat) {
        spaceSpacing = 8 * scale
        edgePadding = 10 * scale
        keyFont = .system(size: 13 * scale, weight: .bold)
        keyMinWidth = 15 * scale
        keyGap = 5 * scale
        iconSize = 21 * scale
        iconPadding = 2 * scale
    }

    /// The width of one window icon with its hover padding.
    var iconSlot: CGFloat { iconSize + 2 * iconPadding }

    /// Full size down to 60% in 2.5% steps, largest first.
    static let all = stride(from: 1.0, through: 0.6, by: -0.025).map {
        SpacesDensity(scale: $0)
    }
}

private struct SpacesDensityKey: EnvironmentKey {
    static let defaultValue = SpacesDensity(scale: 1)
}

extension EnvironmentValues {
    fileprivate var spacesDensity: SpacesDensity {
        get { self[SpacesDensityKey.self] }
        set { self[SpacesDensityKey.self] = newValue }
    }
}

struct SpacesWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    @ObservedObject var viewModel = SpacesViewModel.shared
    @StateObject private var dragModel = SpacesDragModel()
    @State private var expandedGroupedApp: ExpandedGroupedApp?

    @ObservedObject var configManager = ConfigManager.shared
    /// Revealed application menus take the spaces' room on the left.
    @ObservedObject private var appMenus = AppMenusManager.shared
    /// Where the bar placed this widget on screen.
    @State private var placedMinX: CGFloat = 0
    var foregroundHeight: CGFloat { configManager.config.experimental.foreground.resolveHeight() }

    var spaceConfig: ConfigData { configProvider.config["space"]?.dictionaryValue ?? [:] }
    var showEmpty: Bool { spaceConfig["show-empty"]?.boolValue ?? false }

    private var displayedSpaces: [AnySpace] {
        showEmpty ? viewModel.spaces : viewModel.spaces.filter { !$0.windows.isEmpty }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(SpacesDensity.all.indices, id: \.self) { index in
                spacesRow(SpacesDensity.all[index])
            }
        }
        .coordinateSpace(.named(SpacesDragModel.coordinateSpace))
        // Drawn over the whole row so the icon isn't clipped once it leaves
        // its own space.
        .overlay {
            if let windowDrag = dragModel.windowDrag {
                GeometryReader { geometry in
                    WindowDragGhost(window: windowDrag.window)
                        .position(
                            x: windowDrag.location.x,
                            y: geometry.size.height / 2
                        )
                }
                .allowsHitTesting(false)
            }
        }
        .experimentalConfiguration(horizontalPadding: 5, cornerRadius: 10)
        .animation(.smooth(duration: 0.3), value: viewModel.spaces)
        .foregroundStyle(Color.foreground)
        .environmentObject(viewModel)
        .environmentObject(dragModel)
        .zIndex(expandedGroupedApp == nil && !dragModel.isDragging ? 0 : 1)
        // Hovering the Apple logo fades the app menus in over the spaces;
        // the spaces fade out under them, keeping their place.
        .opacity(appMenus.areMenusRevealed ? 0 : 1)
        .allowsHitTesting(!appMenus.areMenusRevealed)
        .animation(.easeInOut(duration: 0.2), value: appMenus.areMenusRevealed)
        // After the Apple logo, start a fixed gap from its glyph rather than
        // a widget gap from its slot.
        .padding(.leading, leadingAdjustment)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: {
            placedMinX = $0
        }
    }

    private var leadingAdjustment: CGFloat {
        guard appMenus.isAppleLogoShown, followsAppMenus, placedMinX > 0 else { return 0 }
        return min(0, AppMenusWidget.appleLogoGlyphMaxX + AppMenusWidget.appleLogoGap - placedMinX)
    }

    /// Anywhere else in the bar the spaces stay where the layout puts them:
    /// pulled to the logo from there, they would be fitted to the wrong room
    /// and run under the notch.
    private var followsAppMenus: Bool {
        let ids = configManager.config.rootToml.widgets.displayed.map(\.id)
        guard let index = ids.firstIndex(of: "default.spaces"), index > 0 else { return false }
        return ids[index - 1] == "default.appmenus"
    }

    private func spacesRow(_ density: SpacesDensity) -> some View {
        HStack(spacing: foregroundHeight < 30 ? 0 : density.spaceSpacing) {
            ForEach(displayedSpaces) { space in
                SpaceView(
                    space: space,
                    expandedGroupedApp: $expandedGroupedApp
                )
            }
        }
        .environment(\.spacesDensity, density)
    }
}

/// Dragging a window icon onto another space moves the window there; dragging
/// a space anywhere outside its window icons swaps it with the space it is
/// dropped on. Both start only after the pointer moves, so taps still work.
private final class SpacesDragModel: ObservableObject {
    static let coordinateSpace = "barik.spaces.row"

    struct WindowDrag {
        let window: AnyWindow
        let sourceSpaceID: String
        /// Pointer location in `coordinateSpace`.
        var location: CGPoint
    }

    @Published private(set) var windowDrag: WindowDrag?
    @Published private(set) var draggedSpaceID: String?
    @Published private(set) var spaceDragOffset: CGFloat = 0
    @Published private(set) var dropTargetID: String?

    /// Frames of the displayed spaces in `coordinateSpace`, by space ID.
    var spaceFrames: [String: CGRect] = [:]

    var isDragging: Bool { windowDrag != nil || draggedSpaceID != nil }

    func windowDragChanged(
        _ window: AnyWindow, from source: AnySpace, location: CGPoint,
        spaces: [AnySpace]
    ) {
        windowDrag = WindowDrag(
            window: window, sourceSpaceID: source.id, location: location)
        updateDropTarget(atX: location.x, excluding: source.id, spaces: spaces)
    }

    /// Moves the dragged window if it was dropped on a space. Returns whether
    /// it was.
    func endWindowDrag(_ viewModel: SpacesViewModel) -> Bool {
        let drag = windowDrag
        let targetID = dropTargetID
        withAnimation(.smooth(duration: 0.25)) {
            windowDrag = nil
            dropTargetID = nil
        }
        guard let drag, let targetID,
            let source = viewModel.spaces.first(where: { $0.id == drag.sourceSpaceID }),
            let target = viewModel.spaces.first(where: { $0.id == targetID })
        else { return false }
        viewModel.moveWindow(drag.window, from: source, to: target)
        return true
    }

    func spaceDragChanged(
        _ space: AnySpace, translation: CGFloat, location: CGPoint,
        spaces: [AnySpace]
    ) {
        draggedSpaceID = space.id
        spaceDragOffset = translation
        updateDropTarget(atX: location.x, excluding: space.id, spaces: spaces)
    }

    /// Swaps the dragged space with the one it was dropped on. Returns whether
    /// it was dropped on one.
    func endSpaceDrag(_ viewModel: SpacesViewModel) -> Bool {
        let sourceID = draggedSpaceID
        let targetID = dropTargetID
        withAnimation(.smooth(duration: 0.25)) {
            draggedSpaceID = nil
            spaceDragOffset = 0
            dropTargetID = nil
        }
        guard let sourceID, let targetID,
            let source = viewModel.spaces.first(where: { $0.id == sourceID }),
            let target = viewModel.spaces.first(where: { $0.id == targetID })
        else { return false }
        viewModel.swapSpaces(source, target)
        return true
    }

    private func updateDropTarget(
        atX x: CGFloat, excluding sourceID: String, spaces: [AnySpace]
    ) {
        let target = spaces.first { space in
            guard space.id != sourceID, !space.isNativeFullscreen,
                let frame = spaceFrames[space.id]
            else { return false }
            return frame.minX <= x && x <= frame.maxX
        }?.id
        if target != dropTargetID {
            withAnimation(.smooth(duration: 0.15)) { dropTargetID = target }
        }
    }
}

/// The icon that follows the pointer while a window is dragged.
private struct WindowDragGhost: View {
    let window: AnyWindow

    var body: some View {
        Group {
            if let icon = window.appIcon {
                Image(nsImage: icon)
                    .resizable()
            } else {
                Image(systemName: "questionmark.circle")
                    .resizable()
            }
        }
        .frame(width: 21, height: 21)
        .scaleEffect(1.15)
        .shadow(color: .iconShadow, radius: 4)
    }
}

/// This view shows a space with its windows.
private struct SpaceView: View {
    @EnvironmentObject var configProvider: ConfigProvider
    @EnvironmentObject var viewModel: SpacesViewModel
    @EnvironmentObject var dragModel: SpacesDragModel

    var config: ConfigData { configProvider.config }
    var spaceConfig: ConfigData { config["space"]?.dictionaryValue ?? [:] }

    @ObservedObject var configManager = ConfigManager.shared
    var foregroundHeight: CGFloat { configManager.config.experimental.foreground.resolveHeight() }
    @Environment(\.spacesDensity) private var density

    var showKey: Bool { spaceConfig["show-key"]?.boolValue ?? true }

    let space: AnySpace
    @Binding var expandedGroupedApp: ExpandedGroupedApp?

    @State var isHovered = false

    var body: some View {
        let isDragged = dragModel.draggedSpaceID == space.id
        cardView(expandedContentEnabled: false)
            .overlay(alignment: .leading) {
                if expandedAppName != nil {
                    cardView(
                        expandedContentEnabled: true,
                        forceOpaqueBackground: true
                    )
                }
            }
            .overlay {
                if dragModel.dropTargetID == space.id {
                    RoundedRectangle(
                        cornerRadius: foregroundHeight < 30 ? 0 : 8,
                        style: .continuous
                    )
                    .strokeBorder(Color.foreground.opacity(0.8), lineWidth: 1.5)
                }
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(SpacesDragModel.coordinateSpace))
            } action: { frame in
                dragModel.spaceFrames[space.id] = frame
            }
            .onDisappear {
                dragModel.spaceFrames[space.id] = nil
            }
            .offset(x: isDragged ? dragModel.spaceDragOffset : 0)
            .scaleEffect(isDragged ? 1.05 : 1)
            .opacity(isDragged ? 0.85 : 1)
            // Child taps and window drags take precedence over this.
            .gesture(
                swapGesture,
                including: viewModel.canRearrange && !space.isNativeFullscreen
                    ? .all : .subviews
            )
            .animation(.smooth(duration: 0.25), value: expandedAppName)
            .zIndex(expandedAppName == nil && !isDragged ? 0 : 1)
    }

    private var swapGesture: some Gesture {
        DragGesture(
            minimumDistance: 6,
            coordinateSpace: .named(SpacesDragModel.coordinateSpace)
        )
        .onChanged { value in
            dragModel.spaceDragChanged(
                space,
                translation: value.translation.width,
                location: value.location,
                spaces: viewModel.spaces
            )
        }
        .onEnded { _ in
            if dragModel.endSpaceDrag(viewModel) {
                expandedGroupedApp = nil
            }
        }
    }

    private var expandedAppName: String? {
        guard expandedGroupedApp?.spaceID == space.id else { return nil }
        return expandedGroupedApp?.appName
    }

    private var groupedWindowsByApp: [String: [AnyWindow]] {
        Dictionary(grouping: space.windows) { $0.appName ?? "" }
            .filter { appName, windows in
                !appName.isEmpty && windows.count > 2
            }
    }

    private var displayItems: [SpaceDisplayItem] {
        var items: [SpaceDisplayItem] = []
        var handledGroupedApps: Set<String> = []

        for window in space.windows {
            guard let appName = window.appName,
                let groupedWindows = groupedWindowsByApp[appName]
            else {
                items.append(.window(window))
                continue
            }

            guard handledGroupedApps.insert(appName).inserted else {
                continue
            }

            items.append(
                .group(
                    GroupedAppDisplay(
                        appName: appName,
                        windows: groupedWindows,
                        icon: window.appIcon
                    )
                )
            )
        }

        return items
    }

    private func toggleGroupedApp(_ appName: String) {
        if expandedAppName == appName {
            expandedGroupedApp = nil
        } else {
            expandedGroupedApp = ExpandedGroupedApp(
                spaceID: space.id,
                appName: appName
            )
        }
    }

    private func collapseExpandedGroup() {
        guard expandedAppName != nil else { return }
        expandedGroupedApp = nil
    }

    @ViewBuilder
    private func cardView(
        expandedContentEnabled: Bool,
        forceOpaqueBackground: Bool = false
    ) -> some View {
        let isFocused = space.windows.contains { $0.isFocused } || space.isFocused

        HStack(spacing: 0) {
            Spacer().frame(width: density.edgePadding)
            if showKey {
                Text(space.id)
                    .font(density.keyFont)
                    .frame(minWidth: density.keyMinWidth)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer().frame(width: density.keyGap)
            }
            HStack(spacing: 2) {
                ForEach(displayItems) { item in
                    switch item {
                    case .window(let window):
                        WindowView(
                            window: window,
                            space: space,
                            onSelect: {
                                collapseExpandedGroup()
                            }
                        )
                    case .group(let group):
                        GroupedWindowView(
                            group: group,
                            space: space,
                            isExpanded: expandedContentEnabled
                                && expandedAppName == group.appName,
                            preserveCollapsedWidth: !expandedContentEnabled,
                            onToggle: {
                                toggleGroupedApp(group.appName)
                            }
                        )
                    }
                }
            }
            Spacer().frame(width: density.edgePadding)
        }
        .frame(height: 30)
        .background {
            backgroundSurface(
                isFocused: isFocused,
                forceOpaque: forceOpaqueBackground
            )
        }
        .onTapGesture {
            viewModel.switchToSpace(space, needWindowFocus: true)
        }
        .animation(.smooth, value: isHovered)
        .onHover { value in
            isHovered = value
        }
    }

    @ViewBuilder
    private func backgroundSurface(
        isFocused: Bool,
        forceOpaque: Bool
    ) -> some View {
        let cornerRadius: CGFloat = foregroundHeight < 30 ? 0 : 8
        let shadowRadius: CGFloat = foregroundHeight < 30 ? 0 : 2
        let tint: Color =
            if foregroundHeight < 30 {
                isFocused ? Color.noActive : Color.clear
            } else {
                isFocused ? Color.active : Color.noActive
            }

        if forceOpaque {
            MaskedGlassSurface(
                cornerRadius: cornerRadius,
                tint: tint,
                shadowRadius: shadowRadius,
                showStroke: foregroundHeight >= 30
            )
        } else {
            RoundedRectangle(
                cornerRadius: cornerRadius,
                style: .continuous
            )
            .fill(tint)
            .shadow(color: .shadow, radius: shadowRadius)
        }
    }
}

/// This view shows a window and its icon.
private struct WindowView: View {
    @EnvironmentObject var configProvider: ConfigProvider
    @EnvironmentObject var viewModel: SpacesViewModel
    @EnvironmentObject var dragModel: SpacesDragModel

    var config: ConfigData { configProvider.config }
    var windowConfig: ConfigData { config["window"]?.dictionaryValue ?? [:] }
    var titleConfig: ConfigData {
        windowConfig["title"]?.dictionaryValue ?? [:]
    }

    @Environment(\.barNotch) private var barNotch
    @Environment(\.spacesDensity) private var density
    @ObservedObject var configManager = ConfigManager.shared

    var showTitle: Bool { windowConfig["show-title"]?.boolValue ?? true }
    /// Defaults to off when the bar reserves room for the notch with a
    /// `notch` item, so the left side keeps the room it has.
    var showTitleOnNotch: Bool {
        windowConfig["show-title-on-notch"]?.boolValue
            ?? !configManager.config.rootToml.widgets.displayed.contains { $0.id == "notch" }
    }
    var effectiveShowTitle: Bool { showTitle && (barNotch == nil || showTitleOnNotch) }
    var maxLength: Int { titleConfig["max-length"]?.intValue ?? 50 }
    var alwaysDisplayAppTitleFor: [String] { titleConfig["always-display-app-name-for"]?.arrayValue?.filter({ $0.stringValue != nil }).map { $0.stringValue! } ?? [] }

    let window: AnyWindow
    let space: AnySpace
    var onSelect: (() -> Void)?

    @State var isHovered = false

    var body: some View {
        let titleMaxLength = maxLength
        let size = density.iconSize
        let sameAppCount = space.windows.filter { $0.appName == window.appName }
            .count
        let title = sameAppCount > 1 && !alwaysDisplayAppTitleFor.contains { $0 == window.appName } ? window.title : (window.appName ?? "")
        let spaceIsFocused = space.windows.contains { $0.isFocused }
        HStack {
            ZStack {
                if let icon = window.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: size, height: size)
                        .shadow(
                            color: .iconShadow,
                            radius: 2
                        )
                } else {
                    Image(systemName: "questionmark.circle")
                        .resizable()
                        .frame(width: size, height: size)
                }
            }
            .opacity(spaceIsFocused && !window.isFocused ? 0.5 : 1)
            if window.isFocused, !title.isEmpty, effectiveShowTitle {
                HStack {
                    Text(
                        title.count > titleMaxLength
                            ? String(title.prefix(titleMaxLength)) + "..."
                            : title
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .shadow(color: .foregroundShadow, radius: 3)
                    .fontWeight(.semibold)
                    Spacer().frame(width: 5)
                }
            }
        }
        .padding(.all, density.iconPadding)
        .background(isHovered || (!effectiveShowTitle && window.isFocused) ? .selected : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.smooth, value: isHovered)
        .frame(height: 30)
        // The ghost following the pointer stands in for the dragged icon.
        .opacity(dragModel.windowDrag?.window.id == window.id ? 0.3 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.switchToSpace(space)
            usleep(100_000)
            viewModel.switchToWindow(window)
            onSelect?()
        }
        .gesture(
            moveGesture,
            including: viewModel.canRearrange && !space.isNativeFullscreen
                ? .all : .subviews
        )
        .onHover { value in
            isHovered = value
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(
            minimumDistance: 6,
            coordinateSpace: .named(SpacesDragModel.coordinateSpace)
        )
        .onChanged { value in
            dragModel.windowDragChanged(
                window,
                from: space,
                location: value.location,
                spaces: viewModel.spaces
            )
        }
        .onEnded { _ in
            if dragModel.endWindowDrag(viewModel) {
                onSelect?()
            }
        }
    }
}

private enum SpaceDisplayItem: Identifiable {
    case window(AnyWindow)
    case group(GroupedAppDisplay)

    var id: String {
        switch self {
        case .window(let window):
            return "window-\(window.id)"
        case .group(let group):
            return "group-\(group.appName)"
        }
    }
}

private struct GroupedAppDisplay {
    let appName: String
    let windows: [AnyWindow]
    let icon: NSImage?

    var isFocused: Bool {
        windows.contains { $0.isFocused }
    }
}

private struct GroupedWindowView: View {
    let group: GroupedAppDisplay
    let space: AnySpace
    let isExpanded: Bool
    let preserveCollapsedWidth: Bool
    let onToggle: () -> Void

    @Environment(\.spacesDensity) private var density
    private var collapsedWidth: CGFloat { density.iconSlot }

    @State private var isHovered = false

    var body: some View {
        Group {
            if preserveCollapsedWidth || !isExpanded {
                content
                    .frame(width: collapsedWidth, height: 30, alignment: .leading)
            } else {
                content
                    .frame(height: 30, alignment: .leading)
            }
        }
        .zIndex(isExpanded ? 1 : 0)
        .animation(.smooth(duration: 0.25), value: isExpanded)
    }

    @ViewBuilder
    private var content: some View {
        if isExpanded {
            HStack(spacing: 0) {
                headerView
                AccordionChildTrayView {
                    ForEach(group.windows) { window in
                        WindowView(
                            window: window,
                            space: space,
                            onSelect: {
                                onToggle()
                            }
                        )
                    }
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 6)
            .background(expandedSurface)
        } else {
            headerView
        }
    }

    private var headerView: some View {
        AccordionStackHeaderView(
            icon: group.icon,
            width: collapsedWidth,
            appName: group.appName,
            windowCount: group.windows.count,
            isFocused: group.isFocused,
            isExpanded: isExpanded,
            isHovered: isHovered
        )
        .frame(width: collapsedWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            onToggle()
        }
        .onHover { value in
            isHovered = value
        }
        .accessibilityLabel(
            Text(
                isExpanded
                    ? "\(group.appName) windows expanded"
                    : "\(group.appName) windows collapsed"
            )
        )
    }

    private var expandedSurface: some View {
        MaskedGlassSurface(
            cornerRadius: 12,
            tint: group.isFocused ? Color.active : Color.noActive,
            shadowRadius: 0,
            showStroke: true
        )
    }
}

private struct AccordionStackHeaderView: View {
    let icon: NSImage?
    let width: CGFloat
    let appName: String
    let windowCount: Int
    let isFocused: Bool
    let isExpanded: Bool
    let isHovered: Bool

    var body: some View {
        let cardOffsets: [CGFloat] = [-4, -2, 0]

        ZStack(alignment: .trailing) {
            ForEach(Array(cardOffsets.enumerated()), id: \.offset) {
                _, xOffset in
                stackChip
                    .offset(x: xOffset, y: 0)
            }
        }
        .frame(width: width, alignment: .trailing)
        .animation(.smooth, value: isHovered)
        .frame(height: 30)
        .contentShape(Rectangle())
        .accessibilityLabel(Text("\(appName), \(windowCount) windows"))
    }

    private var headerIcon: some View {
        ZStack {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: width - 4, height: width - 4)
                    .shadow(color: .iconShadow, radius: 2)
            } else {
                Image(systemName: "questionmark.circle")
                    .resizable()
                    .frame(width: width - 4, height: width - 4)
            }
        }
    }

    private var stackChip: some View {
        headerIcon
            .padding(.all, 2)
            .background(headerBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(headerBorder, lineWidth: 1)
            )
            .frame(width: width, height: 30)
    }

    private var headerBackground: Color {
        if isExpanded {
            return .selected
        }
        if isHovered || isFocused {
            return .selected.opacity(0.8)
        }
        return .clear
    }

    private var headerBorder: Color {
        if isExpanded || isFocused {
            return Color.active.opacity(0.7)
        }
        if isHovered {
            return Color.foreground.opacity(0.3)
        }
        return .clear
    }
}

private struct AccordionChildTrayView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.active.opacity(0.45))
                .frame(width: 3, height: 20)

            HStack(spacing: 2) {
                content
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .frame(height: 30)
    }
}

private struct MaskedGlassSurface: View {
    @ObservedObject private var configManager = ConfigManager.shared

    let cornerRadius: CGFloat
    let tint: Color
    let shadowRadius: CGFloat
    let showStroke: Bool

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: cornerRadius,
            style: .continuous
        )

        shape
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay {
                shape.fill(tint)
            }
            .overlay {
                if configManager.config.experimental.foreground.widgetsBackground.displayed {
                    shape.fill(
                        configManager.config.experimental.foreground.widgetsBackground.blur
                    )
                }
            }
            .overlay {
                if showStroke {
                    shape.strokeBorder(Color.noActive, lineWidth: 1)
                }
            }
            .shadow(color: .shadow, radius: shadowRadius)
    }
}
