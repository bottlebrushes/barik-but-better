import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var backgroundPanel: NSPanel?
    private var menuBarPanel: NSPanel?
    private let contextMenu = MenuBarContextMenu()
    private var eventMonitor: Any?
    private var menuBarRevealMonitor: MenuBarRevealMonitor?
    private var notificationBannerYield: NotificationBannerYield?
    private var systemMenuBarSetting: AnyCancellable?
    /// Whether this holds a cover on the system menu bar for
    /// `system-menu-bar = "hidden"`.
    private var hidesSystemMenuBar = false
    private var systemMenuBarHiddenSetting = false
    /// A full-screen app is in front, so the bar is out of the way.
    private var isFullScreenInFront = false
    private var fullScreenTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let error = ConfigManager.shared.initError {
            showFatalConfigError(message: error)
            return
        }
        
        // Show "What's New" banner if the app version is outdated
        if !VersionChecker.isLatestVersion() {
            VersionChecker.updateVersionFile()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NotificationCenter.default.post(
                    name: Notification.Name("ShowWhatsNewBanner"), object: nil)
            }
        }
        
        MenuBarPopup.setup()
        ScriptWidgetManager.shared.start()
        BarikCommandListener.shared.start()
        setupPanels()
        setupContextMenuMonitor()
        setupMenuBarRevealMonitor()
        followSystemMenuBarSetting()
        followFullScreen()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    /// `system-menu-bar = "hidden"` keeps a cover on the system menu bar for
    /// as long as the setting is on, so it never shows; the bar then stays in
    /// place and above it even while the pointer reveals it.
    private func followSystemMenuBarSetting() {
        systemMenuBarSetting = ConfigManager.shared.$config
            .map { $0.rootToml.systemMenuBar == "hidden" }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hidden in
                self?.systemMenuBarHiddenSetting = hidden
                self?.updateSystemMenuBarCover()
            }
    }

    /// The system menu bar stays hidden while the setting asks for it, except
    /// behind a full-screen app, where the bar steps aside and the system
    /// menu bar is the only one.
    private func updateSystemMenuBarCover() {
        let hidden = systemMenuBarHiddenSetting && !isFullScreenInFront
        guard hidden != hidesSystemMenuBar else { return }
        hidesSystemMenuBar = hidden
        if hidden {
            SystemMenuBarCloak.shared.cover()
        } else {
            SystemMenuBarCloak.shared.uncover()
        }
    }

    /// The bar steps aside while a full-screen app is in front. Entering or
    /// leaving native full screen switches spaces and is followed at once; a
    /// window growing to cover the screen, or going back to its normal size,
    /// sends nothing, so the window list is also checked twice a second.
    private func followFullScreen() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(activeSpaceDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(frontmostAppDidChange(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        fullScreenTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) {
            [weak self] _ in
            self?.updateFullScreen()
        }
        updateFullScreen()
    }

    private func updateFullScreen() {
        guard let screen = NSScreen.main else { return }
        let fullScreen = FullScreenDetector.isFullScreenInFront(on: screen)
        guard fullScreen != isFullScreenInFront else { return }
        isFullScreenInFront = fullScreen
        if fullScreen {
            MenuBarPopup.hide(restoringFocus: false)
            menuBarPanel?.orderOut(nil)
            backgroundPanel?.orderOut(nil)
        } else {
            backgroundPanel?.orderFront(nil)
            menuBarPanel?.orderFrontRegardless()
        }
        updateSystemMenuBarCover()
    }

    @objc private func frontmostAppDidChange(_ notification: Notification) {
        updateFullScreen()
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        setupPanels()
        updateMenuBarPanelLevel()
        updateMenuBarPanelPosition(animated: false)
    }

    @objc private func activeSpaceDidChange(_ notification: Notification) {
        updateFullScreen()
        updateMenuBarPanelLevel()
        updateMenuBarPanelPosition(animated: false)
    }

    /// On macOS 27 an auto-hidden menu bar leaves MenuBarAgent's window over
    /// the bar at `kCGStatusWindowLevel`, which swallows every click. Keep the
    /// bar one level above it while the menu bar is hidden, and back at its
    /// normal level while the menu bar is revealed so the menu bar stays usable.
    /// Notification banners sit below that shield, so the bar also drops back
    /// while the pointer is on a banner, keeping its dismiss button reachable.
    /// While the menu bar is revealed the bar also slides down below it.
    private func setupMenuBarRevealMonitor() {
        guard #available(macOS 27.0, *) else { return }
        menuBarRevealMonitor = MenuBarRevealMonitor { [weak self] in
            self?.updateMenuBarPanelLevel()
            self?.updateMenuBarPanelPosition(animated: true)
        }
        guard menuBarRevealMonitor != nil else { return }
        let bannerYield = NotificationBannerYield { [weak self] in
            self?.updateMenuBarPanelLevel()
        }
        if let menuBarPanel { bannerYield.attach(to: menuBarPanel) }
        notificationBannerYield = bannerYield
        // A system panel Barik opened reveals the menu bar, which Barik keeps
        // invisible meanwhile: the bar then stays where it is, above it.
        NotificationCenter.default.addObserver(
            forName: SystemMenuBarCloak.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateMenuBarPanelLevel()
            self?.updateMenuBarPanelPosition(animated: false)
        }
        updateMenuBarPanelLevel()
        updateMenuBarPanelPosition(animated: false)
    }

    private func updateMenuBarPanelLevel() {
        guard let panel = menuBarPanel else { return }
        let menuBarHidden =
            menuBarRevealMonitor.map { !$0.isMenuBarVisible } ?? false
            || SystemMenuBarCloak.shared.isActive
        let yieldingToBanner = notificationBannerYield?.isYielding ?? false
        let aboveMenuBarShield = menuBarHidden && !yieldingToBanner
        let level =
            aboveMenuBarShield
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.backstopMenu)))
        // Reordering brings the panel to the front of its level; only do it
        // when the level actually changes.
        guard panel.level != level else { return }
        panel.level = level
        // Behind a full-screen app the bar stays ordered out.
        if !isFullScreenInFront { panel.orderFrontRegardless() }
    }

    /// While the system menu bar is revealed, the bar slides down just far
    /// enough for its widgets to clear it, and slides back up when the menu
    /// bar hides.
    private func updateMenuBarPanelPosition(animated: Bool) {
        guard let panel = menuBarPanel, let screen = NSScreen.main else { return }
        let barHeight = ConfigManager.shared.config.experimental.foreground.resolveHeight()
        var offset: CGFloat = 0
        if menuBarRevealMonitor?.isMenuBarVisible == true, !SystemMenuBarCloak.shared.isActive {
            let notchHeight = screen.safeAreaInsets.top
            let menuBarHeight = notchHeight > 0 ? notchHeight : NSStatusBar.system.thickness
            // Widgets are 30 pt tall, centered in the bar.
            offset = max(0, menuBarHeight + 4 - (barHeight - 30) / 2)
        }
        // The panel is only as tall as the bar (MenuBarView's own height): a
        // taller panel centers the bar vertically, mid-screen.
        let height = max(barHeight, 1)
        let frame = NSRect(
            x: screen.frame.minX, y: screen.frame.maxY - height - offset,
            width: screen.frame.width, height: height)
        guard panel.frame != frame else { return }
        guard animated else {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// Configures and displays the background and menu bar panels.
    private func setupPanels() {
        guard let screenFrame = NSScreen.main?.frame else { return }
        setupPanel(
            &backgroundPanel,
            frame: screenFrame,
            level: Int(CGWindowLevelForKey(.desktopWindow)),
            hostingRootView: AnyView(BackgroundView()))
        setupPanel(
            &menuBarPanel,
            frame: screenFrame,
            level: Int(CGWindowLevelForKey(.backstopMenu)),
            hostingRootView: AnyView(MenuBarView()))
    }

    /// Sets up an NSPanel with the provided parameters.
    private func setupPanel(
        _ panel: inout NSPanel?, frame: CGRect, level: Int,
        hostingRootView: AnyView
    ) {
        if let existingPanel = panel {
            existingPanel.setFrame(frame, display: true)
            return
        }

        let newPanel = NSPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false)
        newPanel.level = NSWindow.Level(rawValue: level)
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.collectionBehavior = [.canJoinAllSpaces]
        newPanel.contentView = NSHostingView(rootView: hostingRootView)
        newPanel.orderFront(nil)
        panel = newPanel
    }
    
    private func setupContextMenuMonitor() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) {
            [weak self] event in
            guard let self,
                  let panel = self.menuBarPanel,
                  event.window === panel,
                  let contentView = panel.contentView
            else {
                return event
            }
            let locationInView = contentView.convert(event.locationInWindow, from: nil)
            // Widgets lay out in SwiftUI's top-left coordinates.
            let widgetPoint =
                contentView.isFlipped
                ? locationInView
                : CGPoint(x: locationInView.x, y: contentView.bounds.height - locationInView.y)
            let menu = StatusItemsManager.shared.contextMenu(at: widgetPoint) ?? self.contextMenu
            menu.popUp(
                positioning: nil, at: locationInView, in: contentView)
            return nil
        }
    }

    private func showFatalConfigError(message: String) {
        let alert = NSAlert()
        alert.messageText = "Configuration Error"
        alert.informativeText = "\(message)\n\nPlease double check ~/.barik-config.toml and try again."
        alert.alertStyle = .critical
        alert.addButton(withTitle: "Quit")
        
        alert.runModal()
        NSApplication.shared.terminate(nil)
    }
}
