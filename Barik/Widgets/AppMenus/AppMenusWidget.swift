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
    /// Under `hover`, the pointer is over the Apple logo (or the collapsed
    /// widget) or over the menus that fade in after it.
    @State private var isLogoHovered = false
    @State private var areMenusHovered = false
    @State private var hoverEnd: DispatchWorkItem?
    @State private var isExpanded = false
    /// The widget's left edge on screen, to line the Apple logo up with the
    /// system menu bar's.
    @State private var widgetMinX: CGFloat = 0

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
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: {
            widgetMinX = $0
        }
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        // Only the logo (or the collapsed widget) reveals the menus, so this
        // goes before the overlay that draws them.
        .onHover { setHovered($0, overMenus: false) }
        .overlay(alignment: .leading) {
            if permission.isTrusted && overlaysMenus {
                // Drawn expanded even while fading out, so its contents
                // don't change under the fade.
                applicationPill(collapsed: false)
                    .fixedSize()
                    // Offset rather than padded, so nothing of it lies over
                    // the logo to take its clicks.
                    .offset(x: Self.appleLogoGlyphMaxX + Self.appleLogoGap - widgetMinX)
                    .opacity(showsMenus ? 1 : 0)
                    // Keeps the menus up once shown, but never reveals them:
                    // the hidden menus lie over the spaces.
                    .onHover { hovering in
                        guard !hovering || showsMenus else { return }
                        setHovered(hovering, overMenus: true)
                    }
                    .allowsHitTesting(showsMenus)
            }
        }
        .animation(.smooth(duration: 0.15), value: manager.menus)
        .onAppear {
            permission.requestOnce()
            manager.start()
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

    /// Under `hover`, the menus stay up while the pointer is on the logo or on
    /// them, and for a moment after it leaves, so crossing the gap between
    /// the two doesn't close them.
    private func setHovered(_ hovering: Bool, overMenus: Bool) {
        guard visibility == .hover else { return }
        if overMenus { areMenusHovered = hovering } else { isLogoHovered = hovering }
        hoverEnd?.cancel()
        hoverEnd = nil
        if isLogoHovered || areMenusHovered {
            withAnimation(Self.fade) { isHovered = true }
            return
        }
        let end = DispatchWorkItem { withAnimation(Self.fade) { isHovered = false } }
        hoverEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: end)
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
            onFrameChange: { manager.titleFrames[id] = $0 },
            onDisappear: { manager.titleFrames[id] = nil },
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
private struct AppMenuTitleView<Label: View>: View {
    let id: String
    let isOpen: Bool
    let onFrameChange: (CGRect) -> Void
    let onDisappear: () -> Void
    let action: () -> Void
    let label: Label

    @State private var isHovered = false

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
                        .onAppear { onFrameChange(geometry.frame(in: .global)) }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in
                            onFrameChange(frame)
                        }
                }
            )
            .onDisappear(perform: onDisappear)
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
    }
}
