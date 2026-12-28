import AppKit
import Combine

/// The status items in the system menu bar, and which of them are hidden from
/// or pinned to the bar.
final class StatusItemsManager: NSObject, ObservableObject {
    static let shared = StatusItemsManager()

    @Published private(set) var items: [StatusItem] = []
    @Published private(set) var hidden: Set<String>
    @Published private(set) var pinned: Set<String>

    /// Where each drawn item and the chevron are, in the bar's global SwiftUI
    /// coordinates, for the right-click menu.
    var itemFrames: [String: CGRect] = [:]
    var chevronFrame: CGRect?

    private static let hiddenKey = "StatusItemsHidden"
    private static let pinnedKey = "StatusItemsPinned"

    private var started = false
    private var observers: [NSObjectProtocol] = []
    private var trustCancellable: AnyCancellable?
    private var refreshTimer: Timer?
    private var promptRefreshes: [DispatchWorkItem] = []
    private let readQueue = DispatchQueue(label: "Barik.StatusItems.read", qos: .userInitiated)

    private override init() {
        let defaults = UserDefaults.standard
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        pinned = Set(defaults.stringArray(forKey: Self.pinnedKey) ?? [])
        super.init()
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
    }

    /// Starts following launches and quits. Safe to call from every widget
    /// instance.
    func start() {
        guard !started else { return }
        started = true

        let center = NSWorkspace.shared.notificationCenter
        // An application adds its item a moment after it finishes launching.
        observers.append(
            center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.refresh() }
            })
        for name in [
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.refresh()
                })
        }

        trustCancellable = AccessibilityPermission.shared.$isTrusted
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }

        // Items change their icons and descriptions (the battery's level)
        // without launching or quitting anything.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) {
            [weak self] _ in
            self?.refresh()
        }
    }

    /// Refreshes the icons right away, for a change macOS announced itself
    /// (power connected). The menu bar shows the change a moment after the
    /// announcement, so this reads a few times; reads that find nothing new
    /// capture nothing.
    func refreshPromptly() {
        promptRefreshes.forEach { $0.cancel() }
        promptRefreshes = [0.1, 1, 3].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.refresh(promptly: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    func refresh(promptly: Bool = false, then completion: (() -> Void)? = nil) {
        guard AccessibilityPermission.shared.isTrusted else {
            items = []
            completion?()
            return
        }
        readQueue.async { [weak self] in
            let items = StatusItemsReader.read()
            DispatchQueue.main.async {
                guard let self else { return }
                if self.items != items { self.items = items }
                StatusItemImages.shared.update(items, promptly: promptly)
                completion?()
            }
        }
    }

    /// Presses the real item, which opens its menu or panel just as a click
    /// in the system menu bar would, without showing the system menu bar, and
    /// with a popover moved under `anchor` (in screen coordinates from the top
    /// left). An element that has gone stale, because its application rebuilt
    /// the item, is looked up again once. `onClose` runs on the main thread
    /// once the item's popover or menu has closed.
    ///
    /// Off the main thread and off the read queue: the press does not return
    /// until the owner has handled it, which for a menu can be until it closes.
    func press(_ item: StatusItem, under anchor: CGRect, onClose: (() -> Void)? = nil) {
        SystemMenuExtras.holdStatusItemPopup(pid: item.pid, under: anchor, onClose: onClose)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard item.element.perform(kAXPressAction) == .invalidUIElement else { return }
            DispatchQueue.main.async {
                self?.refresh {
                    guard let self, let fresh = self.items.first(where: { $0.id == item.id })
                    else { return }
                    DispatchQueue.global(qos: .userInitiated).async {
                        fresh.element.perform(kAXPressAction)
                    }
                }
            }
        }
    }

    // MARK: - Hiding and pinning

    func setHidden(_ isHidden: Bool, _ id: String) {
        if isHidden {
            hidden.insert(id)
            pinned.remove(id)
        } else {
            hidden.remove(id)
        }
        persist()
    }

    func setPinned(_ isPinned: Bool, _ id: String) {
        if isPinned {
            pinned.insert(id)
            hidden.remove(id)
        } else {
            pinned.remove(id)
        }
        persist()
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
        defaults.set(pinned.sorted(), forKey: Self.pinnedKey)
    }

    // MARK: - Right-click menu

    /// The menu for a right-click at `point`, in the bar's global SwiftUI
    /// coordinates, or nil when the click was not on this widget.
    func contextMenu(at point: CGPoint) -> NSMenu? {
        if let id = itemFrames.first(where: { $0.value.contains(point) })?.key,
            let item = items.first(where: { $0.id == id })
        {
            return itemMenu(for: item)
        }
        if let chevronFrame, chevronFrame.contains(point) {
            return chevronMenu()
        }
        return nil
    }

    private func itemMenu(for item: StatusItem) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let header = NSMenuItem(title: item.detail, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let isPinned = pinned.contains(item.id)
        menu.addItem(
            menuItem(isPinned ? "Unpin" : "Pin to Bar", #selector(togglePin(_:)), item.id))
        menu.addItem(menuItem("Hide", #selector(hide(_:)), item.id))
        return menu
    }

    private func chevronMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let hiddenItem = NSMenuItem(title: "Hidden Items", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for id in hidden.sorted(by: { displayName(for: $0) < displayName(for: $1) }) {
            submenu.addItem(menuItem(displayName(for: id), #selector(unhide(_:)), id))
        }
        if !hidden.isEmpty {
            submenu.addItem(.separator())
            submenu.addItem(menuItem("Show All", #selector(unhideAll), nil))
        }
        hiddenItem.submenu = submenu
        hiddenItem.isEnabled = !hidden.isEmpty
        menu.addItem(hiddenItem)

        menu.addItem(.separator())
        menu.addItem(menuItem("Refresh", #selector(refreshFromMenu), nil))
        return menu
    }

    /// The name of a hidden item, or its identifier while its application
    /// is not running.
    private func displayName(for id: String) -> String {
        items.first { $0.id == id }?.name ?? id
    }

    private func menuItem(_ title: String, _ action: Selector, _ id: String?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = id
        return item
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setPinned(!pinned.contains(id), id)
    }

    @objc private func hide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setHidden(true, id)
    }

    @objc private func unhide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        setHidden(false, id)
    }

    @objc private func unhideAll() {
        hidden.removeAll()
        persist()
    }

    @objc private func refreshFromMenu() {
        refresh()
    }
}
