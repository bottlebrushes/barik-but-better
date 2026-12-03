import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var backgroundPanel: NSPanel?
    private var menuBarPanel: NSPanel?
    private let contextMenu = MenuBarContextMenu()
    private var eventMonitor: Any?
    private var menuBarRevealMonitor: MenuBarRevealMonitor?
    private var notificationBannerYield: NotificationBannerYield?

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

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    @objc private func screenParametersDidChange(_ notification: Notification) {
        setupPanels()
        updateMenuBarPanelLevel()
    }

    @objc private func activeSpaceDidChange(_ notification: Notification) {
        updateMenuBarPanelLevel()
    }

    /// On macOS 27 an auto-hidden menu bar leaves MenuBarAgent's window over
    /// the bar at `kCGStatusWindowLevel`, which swallows every click. Keep the
    /// bar one level above it while the menu bar is hidden, and back at its
    /// normal level while the menu bar is revealed so the menu bar stays usable.
    /// Notification banners sit below that shield, so the bar also drops back
    /// while the pointer is on a banner, keeping its dismiss button reachable.
    private func setupMenuBarRevealMonitor() {
        guard #available(macOS 27.0, *) else { return }
        menuBarRevealMonitor = MenuBarRevealMonitor { [weak self] in
            self?.updateMenuBarPanelLevel()
        }
        guard menuBarRevealMonitor != nil else { return }
        let bannerYield = NotificationBannerYield { [weak self] in
            self?.updateMenuBarPanelLevel()
        }
        if let menuBarPanel { bannerYield.attach(to: menuBarPanel) }
        notificationBannerYield = bannerYield
        // The menu bar can be revealed on one space and hidden on another.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange(_:)),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil)
        updateMenuBarPanelLevel()
    }

    private func updateMenuBarPanelLevel() {
        guard let panel = menuBarPanel else { return }
        let menuBarHidden = menuBarRevealMonitor.map { !$0.isMenuBarVisible } ?? false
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
        panel.orderFrontRegardless()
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
