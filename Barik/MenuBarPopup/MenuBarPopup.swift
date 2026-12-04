import SwiftUI

private var panel: HidingPanel?

class HidingPanel: NSPanel, NSWindowDelegate {
    var hideWorkItem: DispatchWorkItem?

    override var canBecomeKey: Bool {
        return true
    }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing bufferingType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect, styleMask: style, backing: bufferingType,
            defer: flag)
        self.delegate = self
    }

    func windowDidResignKey(_ notification: Notification) {
        // Something else took keyboard focus, so it stays there; unless it is
        // the popup of an item opened from the tray, which stays open with it.
        guard !MenuBarPopup.isHeldOpen else { return }
        MenuBarPopup.hide(restoringFocus: false)
    }

    /// Escape closes the popup, as it does a menu. It reaches here whether the panel or a control in the popup has
    /// keyboard focus, unless the focused control handles Escape itself.
    override func cancelOperation(_ sender: Any?) {
        MenuBarPopup.hide(restoringFocus: true)
    }
}

class MenuBarPopup {
    static var lastContentIdentifier: String? = nil
    /// The popup is shown or appearing, as opposed to hidden or disappearing.
    private static var isShown = false
    /// The app that was frontmost when the popup opened, which gets keyboard focus back when it closes.
    private static var previousApp: NSRunningApplication?
    /// Watches clicks in other apps while the popup is shown, which close it.
    private static var outsideClickMonitor: Any?
    /// While an item opened from the tray shows its own popup, the tray stays
    /// open even though that popup takes keyboard focus, and clicks in it.
    static var isHeldOpen = false

    static func show<Content: View>(
        rect: CGRect, id: String, @ViewBuilder content: @escaping () -> Content
    ) {
        guard let panel = panel else { return }

        if isShown, panel.isKeyWindow, lastContentIdentifier == id {
            hide(restoringFocus: true)
            return
        }

        let isContentChange =
            panel.isKeyWindow
            && (lastContentIdentifier != nil && lastContentIdentifier != id)
        lastContentIdentifier = id

        panel.hideWorkItem?.cancel()
        panel.hideWorkItem = nil

        if !panel.isKeyWindow {
            let frontmost = NSWorkspace.shared.frontmostApplication
            previousApp = frontmost == NSRunningApplication.current ? nil : frontmost
        }
        if !isShown {
            isShown = true
            startOutsideClickMonitor()
        }

        if panel.isKeyWindow {
            NotificationCenter.default.post(
                name: .willChangeContent, object: nil)
            let baseDuration =
                Double(Constants.menuBarPopupAnimationDurationInMilliseconds)
                / 1000.0
            let duration = isContentChange ? baseDuration / 2 : baseDuration
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                panel.contentView = NSHostingView(
                    rootView:
                        MenuBarPopupView(widgetRect: rect) {
                            content()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(UUID())
                )
                panel.makeKeyAndOrderFront(nil)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .willShowWindow, object: nil)
                }
            }
        } else {
            panel.contentView = NSHostingView(
                rootView:
                    MenuBarPopupView(widgetRect: rect) {
                        content()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            )
            panel.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .willShowWindow, object: nil)
            }
        }
    }

    /// Hides the popup: clicking its widget again, pressing Escape, clicking another app, or the panel losing key
    /// status. Ordering the panel out also makes it lose key status, which then finds the popup already hiding.
    /// - Parameter restoringFocus: Give keyboard focus back to the app that had it before the popup opened, when
    ///   the popup closes by itself rather than because something else took focus.
    static func hide(restoringFocus: Bool) {
        guard isShown, let panel = panel else { return }
        isShown = false
        stopOutsideClickMonitor()
        // End editing now, so a focused field in the popup commits its text and stops taking keystrokes.
        panel.makeFirstResponder(nil)
        NotificationCenter.default.post(name: .willHideWindow, object: nil)

        let workItem = DispatchWorkItem {
            panel.hideWorkItem = nil
            lastContentIdentifier = nil
            panel.orderOut(nil)
            if restoringFocus {
                restoreFocus()
            }
            previousApp = nil
        }
        panel.hideWorkItem = workItem
        let duration =
            Double(Constants.menuBarPopupAnimationDurationInMilliseconds) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    /// Ordering the panel out hands keyboard focus back to the active app by itself, as the panel never activates
    /// Barik. Should Barik have become active while the popup was open, it gives activation back to the app that was
    /// frontmost before, instead of keeping it.
    private static func restoreFocus() {
        guard NSApp.isActive, let app = previousApp, !app.isTerminated else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
    }

    /// A click in another app closes the popup. Usually that app also takes key status from the panel, but not when
    /// it is a panel that does not take keyboard focus, or the system menu bar.
    private static func startOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { _ in
            if isHeldOpen, SystemMenuExtras.isPointerOnHeldPopup() { return }
            hide(restoringFocus: false)
        }
    }

    private static func stopOutsideClickMonitor() {
        guard let monitor = outsideClickMonitor else { return }
        NSEvent.removeMonitor(monitor)
        outsideClickMonitor = nil
    }

    static func setup() {
        guard let screen = NSScreen.main else { return }

        // Use full screen frame so the panel covers the entire screen including menu bar area
        // This ensures consistent positioning regardless of dock position or menu bar configuration
        let panelFrame = screen.frame

        let newPanel = HidingPanel(
            contentRect: panelFrame,
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.level = NSWindow.Level(
            rawValue: Int(CGWindowLevelForKey(.floatingWindow)))
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.collectionBehavior = [.canJoinAllSpaces]

        panel = newPanel
    }
}
