import AppKit
import Combine

/// Tracks the frontmost application and the titles of its menu bar.
///
/// One instance, because the frontmost application is a property of the
/// machine rather than of a widget.
final class AppMenusManager: ObservableObject {
    static let shared = AppMenusManager()

    @Published private(set) var applicationName = ""
    @Published private(set) var appleMenu: AppMenuTitle?
    /// The application's own menus, its name menu first.
    @Published private(set) var menus: [AppMenuTitle] = []
    /// The title whose menu is popped up, highlighted like the system's own.
    @Published var openMenuID: String?
    /// Whether a `hover` or `click` widget is showing its menu titles; the
    /// spaces widget steps aside meanwhile so the titles have the room.
    @Published var areMenusRevealed = false
    /// Whether the Apple logo is drawn at the system menu bar's position; the
    /// spaces then line up with it instead of the bar's padding.
    @Published var isAppleLogoShown = false

    /// Fires when a run of popped-up menus ends, however it ended.
    let menuSessionEnded = PassthroughSubject<Void, Never>()

    /// Where each title is drawn, in the bar's global SwiftUI coordinates.
    /// Used to place menus and to switch between them as the pointer moves
    /// along the bar while one is open.
    private(set) var titleFrames: [String: CGRect] = [:]
    /// The view that reported each title's frame. A view showing another
    /// title, or a view going while a new one already shows its title, must
    /// not remove a frame it no longer owns.
    private var titleFrameOwners: [String: UUID] = [:]

    func setTitleFrame(_ frame: CGRect, for id: String, owner: UUID) {
        titleFrames[id] = frame
        titleFrameOwners[id] = owner
    }

    func removeTitleFrame(for id: String, owner: UUID) {
        guard titleFrameOwners[id] == owner else { return }
        titleFrames[id] = nil
        titleFrameOwners[id] = nil
    }

    private(set) var pid: pid_t = 0

    private var started = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var trustCancellable: AnyCancellable?
    private var observer: AXObserver?
    private var observedMenuBar: AXUIElement?
    private var pendingRefresh: DispatchWorkItem?
    private let readQueue = DispatchQueue(label: "Barik.AppMenus.read", qos: .userInitiated)

    private init() {}

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        stopObserving()
    }

    /// Starts following the frontmost application. Safe to call from every
    /// widget instance.
    func start() {
        guard !started else { return }
        started = true

        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.refresh()
            })
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let terminated =
                    notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
                guard let self, terminated?.processIdentifier == self.pid else { return }
                self.refresh()
            })

        // Publishes the current state on subscription, which does the first
        // read. `@Published` publishes before the value is stored, so the read
        // waits a turn of the run loop.
        trustCancellable = AccessibilityPermission.shared.$isTrusted
            .removeDuplicates()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
    }

    /// Re-reads after a short pause, so a burst of Accessibility
    /// notifications costs one read.
    func scheduleRefresh() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// Delays before reading a menu bar again that came back missing or
    /// with no more than the application's own menu: an application that has
    /// just launched sets its menu bar up a moment after it comes forward.
    private static let retryDelays: [TimeInterval] = [0.25, 0.5, 1, 2, 4]

    func refresh() {
        refresh(attempt: 0)
    }

    private func refresh(attempt: Int) {
        pendingRefresh?.cancel()
        pendingRefresh = nil

        guard AccessibilityPermission.shared.isTrusted,
            let application = targetApplication()
        else {
            stopObserving()
            pid = 0
            publish(name: "", bar: nil)
            return
        }

        let pid = application.processIdentifier
        let name = application.localizedName ?? ""
        if pid != self.pid {
            self.pid = pid
            observe(pid)
        }

        readQueue.async { [weak self] in
            let bar = AppMenuReader.menuBar(of: pid)
            DispatchQueue.main.async {
                guard let self, self.pid == pid else { return }
                self.publish(name: name, bar: bar)
                self.observeMenuBar(bar?.element)
                let isIncomplete = bar == nil || bar?.apple == nil || (bar?.menus.count ?? 0) <= 1
                guard isIncomplete, attempt < Self.retryDelays.count else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelays[attempt]) {
                    [weak self] in
                    guard let self, self.pid == pid else { return }
                    self.refresh(attempt: attempt + 1)
                }
            }
        }
    }

    func menuDidEnd() {
        openMenuID = nil
        menuSessionEnded.send()
    }

    private func publish(name: String, bar: AppMenuBar?) {
        if applicationName != name { applicationName = name }
        if appleMenu != bar?.apple { appleMenu = bar?.apple }
        let menus = bar?.menus ?? []
        if self.menus != menus { self.menus = menus }
    }

    /// The frontmost application, unless that is Barik itself, in which case
    /// whichever application was being shown stays.
    private func targetApplication() -> NSRunningApplication? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let frontmost = NSWorkspace.shared.frontmostApplication,
            frontmost.processIdentifier != ownPID
        {
            return frontmost
        }
        return pid == 0 ? nil : NSRunningApplication(processIdentifier: pid)
    }

    // MARK: - Accessibility notifications

    private static let callback: AXObserverCallback = { _, _, _, refcon in
        guard let refcon else { return }
        Unmanaged<AppMenusManager>.fromOpaque(refcon).takeUnretainedValue().scheduleRefresh()
    }

    private var refcon: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    /// Applications that change their menus while staying in front mostly do
    /// it when another of their windows takes focus, so those notifications
    /// are watched on the application. Changes to the menu bar itself are
    /// watched on the menu bar, for applications that report them.
    private func observe(_ pid: pid_t) {
        stopObserving()
        var created: AXObserver?
        guard AXObserverCreate(pid, Self.callback, &created) == .success, let created else {
            return
        }
        let application = AXUIElement.application(pid)
        for notification in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
            AXObserverAddNotification(created, application, notification as CFString, refcon)
        }
        CFRunLoopAddSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
    }

    private static let menuBarNotifications = [
        kAXCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification,
    ]

    private func observeMenuBar(_ bar: AXUIElement?) {
        guard let observer else { return }
        if let observedMenuBar, let bar, CFEqual(observedMenuBar, bar) { return }
        if let observedMenuBar {
            for notification in Self.menuBarNotifications {
                AXObserverRemoveNotification(observer, observedMenuBar, notification as CFString)
            }
        }
        observedMenuBar = bar
        guard let bar else { return }
        for notification in Self.menuBarNotifications {
            AXObserverAddNotification(observer, bar, notification as CFString, refcon)
        }
    }

    private func stopObserving() {
        guard let observer else { return }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.observer = nil
        observedMenuBar = nil
    }
}
