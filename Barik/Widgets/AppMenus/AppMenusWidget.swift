import SwiftUI

/// The frontmost application's name and menu titles. Clicking a title opens
/// that menu as a real menu, and choosing an entry presses the original item.
struct AppMenusWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }

    /// When the menu titles after the application name are drawn.
    private enum Visibility: String {
        /// Always, like the system menu bar.
        case always
        /// While the pointer is over the widget.
        case hover
        /// After clicking the application name, until a menu closes or
        /// another application comes to the front.
        case click
    }

    private var visibility: Visibility {
        Visibility(rawValue: config["visibility"]?.stringValue ?? "") ?? .always
    }
    /// Menus drawn after the application name; the rest go behind a chevron.
    /// Zero draws them all.
    private var maxMenus: Int { max(config["max-menus"]?.intValue ?? 8, 0) }
    private var showAppleMenu: Bool { config["show-apple-menu"]?.boolValue ?? false }

    @ObservedObject private var manager = AppMenusManager.shared
    @ObservedObject private var permission = AccessibilityPermission.shared
    @State private var isHovered = false
    /// Under `hover`, notices the pointer leaving the widget and the menus
    /// shown after it.
    @State private var pointerWatch: Timer?
    @State private var isExpanded = false
    /// The widget's frame on screen, to line the Apple logo up with the
    /// system menu bar's and to tell when the pointer leaves it.
    @State private var widgetFrame: CGRect = .zero
    /// The menus drawn over the spaces after the logo, on screen: the whole
    /// pill, not just its titles, since a just-launched application's name
    /// is plain text until its menus are read.
    @State private var overlayFrame: CGRect = .zero
    private var widgetMinX: CGFloat { widgetFrame.minX }

    /// Where the system menu bar draws the Apple menu: 34 pt wide from x 10.
    private static let systemAppleMenuX: CGFloat = 10
    private static let systemAppleMenuWidth: CGFloat = 34
    /// The right edge of the Apple logo's glyph on screen.
    static var appleLogoGlyphMaxX: CGFloat {
        systemAppleMenuX + (systemAppleMenuWidth + appleLogoImage.size.width) / 2
    }
    /// Between the logo's glyph and whatever follows it (the spaces, or the
    /// app menus once revealed).
    static let appleLogoGap: CGFloat = 14

    private static let overflowID = "overflow"

    private var applicationMenu: AppMenuTitle? { manager.menus.first }

    private var otherMenus: ArraySlice<AppMenuTitle> { manager.menus.dropFirst() }

    private var visibleMenus: [AppMenuTitle] {
        maxMenus == 0 ? Array(otherMenus) : Array(otherMenus.prefix(maxMenus))
    }

    private var overflowMenus: [AppMenuTitle] {
        maxMenus == 0 ? [] : Array(otherMenus.dropFirst(maxMenus))
    }

    private var showsMenus: Bool {
        switch visibility {
        case .always: true
        case .hover: isHovered || manager.openMenuID != nil
        case .click: isExpanded
        }
    }

    /// Shown whenever asked for, also while the front application's menu bar
    /// is still being read: an application that has just launched has none
    /// for a moment, and the logo shouldn't give way to its icon meanwhile.
    private var showsAppleLogo: Bool { showAppleMenu }

    private var collapsed: Bool { visibility != .always && !showsMenus }

    /// Under `hover`, the Apple logo alone stands in for the app's name and
    /// menus until the pointer reaches it.
    private var showsApplicationPart: Bool {
        !(collapsed && visibility == .hover && showsAppleLogo)
    }

    /// Under `hover` with the Apple logo, the app's name and menus fade in
    /// over whatever follows the logo (the spaces fade out under them), the
    /// way Control Center's panels fade, rather than pushing it aside.
    private var overlaysMenus: Bool { visibility == .hover && showsAppleLogo }

    private static let fade = Animation.easeInOut(duration: 0.2)

    var body: some View {
        HStack(spacing: 0) {
            if !permission.isTrusted {
                permissionPrompt
                    .experimentalConfiguration(horizontalPadding: 5, cornerRadius: 15)
            } else {
                if showsAppleLogo {
                    appleLogo
                }
                if showsApplicationPart && !overlaysMenus {
                    applicationPill(collapsed: collapsed)
                        .padding(.leading, showsAppleLogo ? logoGapPadding : 0)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            widgetFrame = $0
        }
        .background(.black.opacity(0.001))
        // Only the logo (or the collapsed widget) reveals the menus, so this
        // goes before the overlay that draws them.
        .onHover { if $0 { reveal() } }
        .overlay(alignment: .leading) {
            if permission.isTrusted && overlaysMenus {
                // Drawn expanded even while fading out, so its contents
                // don't change under the fade.
                applicationPill(collapsed: false)
                    .fixedSize()
                    // Measured inside the offset, which moves what it draws
                    // but not its own frame.
                    .background {
                        Color.clear.onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .global)
                        } action: {
                            overlayFrame = $0
                        }
                    }
                    // Offset rather than padded, so nothing of it lies over
                    // the logo to take its clicks.
                    .offset(x: Self.appleLogoGlyphMaxX + Self.appleLogoGap - widgetMinX)
                    .opacity(showsMenus ? 1 : 0)
                    // The hidden menus lie over the spaces.
                    .allowsHitTesting(showsMenus)
            }
        }
        .animation(.smooth(duration: 0.15), value: manager.menus)
        .onAppear {
            permission.requestOnce()
            manager.start()
        }
        .onDisappear {
            pointerWatch?.invalidate()
            pointerWatch = nil
        }
        .onChange(of: manager.pid) { _, _ in
            isExpanded = false
        }
        .onChange(of: showsMenus, initial: true) { _, shown in
            manager.areMenusRevealed = visibility != .always && shown
        }
        .onChange(of: permission.isTrusted && showsAppleLogo, initial: true) { _, shown in
            manager.isAppleLogoShown = shown
        }
        .onReceive(manager.menuSessionEnded) {
            if visibility == .click {
                withAnimation(.smooth(duration: 0.15)) { isExpanded = false }
            }
        }
    }

    /// The Apple logo at the size and position the system menu bar draws it,
    /// without a pill, however far the bar is inset.
    private var appleLogo: some View {
        title(id: "apple") {
            // As an image rather than text, so the glyph's own bounds (not
            // the text line's) are what gets centered with the other icons,
            // then raised so its body, not body and leaf, is centered.
            Image(nsImage: Self.appleLogoImage)
                .renderingMode(.template)
                .offset(y: -Self.appleLogoBodyDrop)
        }
        .frame(width: Self.systemAppleMenuWidth)
        .padding(.leading, Self.systemAppleMenuX - widgetMinX)
    }

    /// 16.4 pt matches the system menu bar's Apple logo, measured on screen.
    private static let appleLogoImage: NSImage = {
        let symbol = NSImage(systemSymbolName: "apple.logo", accessibilityDescription: "Apple")!
        return symbol.withSymbolConfiguration(.init(pointSize: 16.4, weight: .regular)) ?? symbol
    }()

    /// How far the middle of the logo's body sits below the middle of the
    /// whole glyph: the leaf above the body takes the top of the image.
    /// Measured from the drawn glyph, below its leaf's gap.
    private static let appleLogoBodyDrop: CGFloat = {
        let image = appleLogoImage
        let scale: CGFloat = 4
        let width = Int(image.size.width * scale)
        let height = Int(image.size.height * scale)
        guard width > 0, height > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return 0 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()

        // Rows from the top that have ink.
        let inked = (0..<height).map { y in
            (0..<width).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
        }
        guard let top = inked.firstIndex(of: true), let bottom = inked.lastIndex(of: true),
            let gap = inked[top...].firstIndex(of: false), gap < bottom,
            let bodyTop = inked[gap...].firstIndex(of: true)
        else { return 0 }
        let bodyMiddle = CGFloat(bodyTop + bottom + 1) / 2
        return (bodyMiddle - CGFloat(height) / 2) / scale
    }()

    /// From the Apple logo's slot to the application name's pill, so the pill
    /// starts a fixed gap after the logo's glyph.
    private var logoGapPadding: CGFloat {
        Self.appleLogoGlyphMaxX + Self.appleLogoGap
            - (Self.systemAppleMenuX + Self.systemAppleMenuWidth)
    }

    private func applicationPill(collapsed: Bool) -> some View {
        HStack(spacing: 0) { applicationPart(collapsed: collapsed) }
            .experimentalConfiguration(horizontalPadding: 5, cornerRadius: 15)
    }

    /// Under `hover`, the menus come up when the pointer reaches the logo (or
    /// the collapsed widget), and stay up while it is on the widget or on
    /// them, and for a moment after it leaves, so crossing the gap between
    /// the two doesn't close them.
    ///
    /// Leaving is told from the pointer's position rather than from hover
    /// events: those miss the pointer arriving on menus that have just faded
    /// in over the spaces, and leaving while a menu is open, which left the
    /// menus fading out under the pointer, or never.
    private func reveal() {
        guard visibility == .hover else { return }
        withAnimation(Self.fade) { isHovered = true }
        guard pointerWatch == nil else { return }
        var lastOver = Date()
        let watch = Timer(timeInterval: 0.05, repeats: true) { _ in
            if manager.openMenuID != nil || isPointerOverWidget() {
                lastOver = Date()
            } else if Date().timeIntervalSince(lastOver) >= 0.2 {
                pointerWatch?.invalidate()
                pointerWatch = nil
                withAnimation(Self.fade) { isHovered = false }
            }
        }
        RunLoop.main.add(watch, forMode: .common)
        pointerWatch = watch
    }

    /// Whether the pointer is on the widget, or on the menus drawn over the
    /// spaces after it, in the bar's coordinates (the bar spans its screen
    /// from the top-left corner). The logo is drawn out to the system Apple
    /// menu's place, past the widget's own frame, so its title's frame counts
    /// too.
    private func isPointerOverWidget() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else {
            return false
        }
        let point = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
        var area = widgetFrame.union(manager.titleFrames["apple"] ?? .null)
        if overlaysMenus { area = area.union(overlayFrame) }
        return point.x >= area.minX && point.x <= area.maxX
            && point.y >= widgetFrame.minY && point.y <= widgetFrame.maxY
    }

    @ViewBuilder
    private func applicationPart(collapsed: Bool) -> some View {
        if collapsed, let icon = NSRunningApplication(processIdentifier: manager.pid)?.icon {
            // Collapsed: the front app's icon stands in for its name and
            // menus until the pointer reaches it.
            title(id: applicationMenu?.id ?? "application", action: openApplicationMenu) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
            }
        } else if let applicationMenu {
            title(id: applicationMenu.id, action: openApplicationMenu) {
                Text(applicationMenu.title).font(.headline)
            }
        } else if !manager.applicationName.isEmpty {
            Text(manager.applicationName)
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 7)
        }

        if !collapsed {
            ForEach(visibleMenus) { menu in
                title(id: menu.id) {
                    Text(menu.title).font(.system(size: 13))
                }
            }
            if !overflowMenus.isEmpty {
                title(id: Self.overflowID) {
                    Image(systemName: "chevron.right.2")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
        }
    }

    private func title<Label: View>(
        id: String, action: (() -> Void)? = nil, @ViewBuilder label: () -> Label
    ) -> some View {
        AppMenuTitleView(
            id: id,
            isOpen: manager.openMenuID == id,
            manager: manager,
            action: action ?? { open(id) },
            label: label())
    }

    /// Under `click` the application name is what reveals the other titles,
    /// and opens its own menu once they are showing.
    private func openApplicationMenu() {
        guard let applicationMenu else { return }
        if visibility == .click && !isExpanded {
            withAnimation(.smooth(duration: 0.15)) { isExpanded = true }
            return
        }
        open(applicationMenu.id)
    }

    private func open(_ id: String) {
        AppMenuPresenter.present(id: id, manager: manager, resolve: source(for:))
    }

    private func source(for id: String) -> AppMenuSource? {
        if id == Self.overflowID {
            let overflow = overflowMenus
            return overflow.isEmpty ? nil : .overflow(overflow)
        }
        if id == "apple" {
            return manager.appleMenu.map(AppMenuSource.menu)
        }
        return manager.menus.first { $0.id == id }.map(AppMenuSource.menu)
    }

    /// Without Accessibility there is nothing to read, so the widget says so
    /// and opens the right settings pane rather than drawing nothing.
    private var permissionPrompt: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 11))
            Text("Allow Accessibility").font(.system(size: 13))
        }
        .padding(.horizontal, 7)
        .contentShape(Rectangle())
        .onTapGesture { permission.openSettings() }
        .help("Barik needs Accessibility access to read application menus")
    }
}

/// One title in the bar, lit under the pointer and while its menu is open.
///
/// Reports where it is drawn under its title's id. The view drawing the
/// application's name stays the same view from one application to the next
/// with only its id changing, so it moves its frame to the new id rather than
/// leaving the old application's name behind: a stale frame there, over the
/// titles after it, took the pointer from them and closed their menus as
/// they opened.
private struct AppMenuTitleView<Label: View>: View {
    let id: String
    let isOpen: Bool
    let manager: AppMenusManager
    let action: () -> Void
    let label: Label

    @State private var isHovered = false
    @State private var owner = UUID()

    var body: some View {
        label
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.foregroundOutside.opacity(isOpen ? 0.2 : isHovered ? 0.1 : 0))
            )
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .onAppear {
                            manager.setTitleFrame(geometry.frame(in: .global), for: id, owner: owner)
                        }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in
                            manager.setTitleFrame(frame, for: id, owner: owner)
                        }
                        .onChange(of: id) { old, new in
                            manager.removeTitleFrame(for: old, owner: owner)
                            manager.setTitleFrame(geometry.frame(in: .global), for: new, owner: owner)
                        }
                }
            )
            .onDisappear { manager.removeTitleFrame(for: id, owner: owner) }
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
    }
}
