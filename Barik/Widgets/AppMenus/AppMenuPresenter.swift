import AppKit

/// What a title in the bar opens.
enum AppMenuSource {
    /// One of the application's menus.
    case menu(AppMenuTitle)
    /// The menus that did not fit, each as a submenu.
    case overflow([AppMenuTitle])
}

/// Mirrors an application menu into a real `NSMenu` and pops it up under the
/// bar.
///
/// A real `NSMenu` draws, scrolls and navigates exactly like every other menu
/// on the system. Its entries are read from Accessibility when it opens, and
/// each submenu when it is about to open, so a deep menu costs nothing until
/// someone looks at it. Choosing an entry presses the original item.
final class AppMenuPresenter: NSObject, NSMenuDelegate {
    /// Kept until the next presentation: a menu does not retain its delegate
    /// or its items' target, and the chosen item's action can arrive after
    /// tracking has ended.
    private static var current: AppMenuPresenter?
    private static var isPresenting = false

    private let manager: AppMenusManager
    private let screen: NSScreen?
    private var submenuOwners: [ObjectIdentifier: AXUIElement] = [:]
    private var pressTargets: [AXUIElement] = []
    private weak var trackedMenu: NSMenu?
    private var switchTarget: String?

    private init(manager: AppMenusManager, screen: NSScreen?) {
        self.manager = manager
        self.screen = screen
    }

    /// Pops up the menu for `id`, then whichever title the pointer moves to
    /// while it is open, the way the system menu bar does.
    static func present(
        id: String, manager: AppMenusManager, resolve: @escaping (String) -> AppMenuSource?
    ) {
        guard !isPresenting else { return }
        isPresenting = true
        let screen = NSApp.currentEvent?.window?.screen ?? NSScreen.main

        // Leave the tap handler before entering menu tracking.
        DispatchQueue.main.async {
            var next: String? = id
            while let id = next, let source = resolve(id), let rect = manager.titleFrames[id] {
                let presenter = AppMenuPresenter(manager: manager, screen: screen)
                current = presenter
                next = presenter.popUp(source, id: id, below: rect)
            }
            isPresenting = false
            manager.menuDidEnd()
        }
    }

    /// Runs one menu and returns the title to open next, if the pointer moved
    /// onto another one.
    private func popUp(_ source: AppMenuSource, id: String, below rect: CGRect) -> String? {
        let menu = makeMenu()
        switch source {
        case .menu(let title):
            populate(menu, with: AppMenuReader.entries(under: title.element))
        case .overflow(let titles):
            for title in titles {
                let item = NSMenuItem(title: title.title, action: nil, keyEquivalent: "")
                item.submenu = makeSubmenu(for: title.element, title: title.title)
                menu.addItem(item)
            }
        }
        // Nothing to show usually means the application rebuilt its menu bar
        // and the element is gone.
        guard menu.numberOfItems > 0 else {
            manager.refresh()
            return nil
        }

        trackedMenu = menu
        manager.openMenuID = id
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.switchIfPointerMoved(from: id)
        }
        RunLoop.main.add(timer, forMode: .common)

        let frame = screen?.frame ?? .zero
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY),
            in: nil)

        timer.invalidate()
        return switchTarget
    }

    private func switchIfPointerMoved(from id: String) {
        guard switchTarget == nil, let frame = screen?.frame else { return }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
        guard
            let target = manager.titleFrames.first(where: { $0.value.contains(point) })?.key,
            target != id
        else { return }
        switchTarget = target
        trackedMenu?.cancelTrackingWithoutAnimation()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    private func makeSubmenu(for owner: AXUIElement, title: String) -> NSMenu {
        let submenu = makeMenu()
        submenu.title = title
        submenuOwners[ObjectIdentifier(submenu)] = owner
        return submenu
    }

    private func populate(_ menu: NSMenu, with entries: [AppMenuEntry]) {
        for entry in entries {
            guard !entry.isSeparator else {
                menu.addItem(.separator())
                continue
            }

            // The key equivalent is only for display. It is live only while
            // this menu is open, where it does what the real one would.
            let item = NSMenuItem(
                title: entry.title, action: nil, keyEquivalent: entry.keyEquivalent)
            item.keyEquivalentModifierMask = entry.modifiers
            item.isAlternate = entry.isAlternate
            item.isEnabled = entry.isEnabled
            item.state = entry.state

            if entry.hasSubmenu {
                item.submenu = makeSubmenu(for: entry.element, title: entry.title)
            } else if entry.isEnabled {
                item.target = self
                item.action = #selector(select(_:))
                item.tag = pressTargets.count
                pressTargets.append(entry.element)
            }
            menu.addItem(item)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let owner = submenuOwners.removeValue(forKey: ObjectIdentifier(menu)) else {
            return
        }
        menu.removeAllItems()
        populate(menu, with: AppMenuReader.entries(under: owner))
    }

    @objc private func select(_ sender: NSMenuItem) {
        guard pressTargets.indices.contains(sender.tag) else { return }
        let manager = manager
        AppMenuReader.press(pressTargets[sender.tag]) {
            manager.scheduleRefresh()
        }
    }
}
