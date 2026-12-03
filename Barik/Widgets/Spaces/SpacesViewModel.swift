import AppKit
import Combine
import Foundation

class SpacesViewModel: ObservableObject {
    @Published var spaces: [AnySpace] = []
    /// Whether window icons and spaces can be dragged onto other spaces.
    @Published private(set) var canRearrange = false
    private var provider: AnySpacesProvider?
    private var cancellables: Set<AnyCancellable> = []
    private var spacesById: [String: AnySpace] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Runs rearranging commands and capability checks in order.
    private let rearrangeQueue = DispatchQueue(
        label: "com.barik.spaces.rearrange", qos: .userInitiated)
    /// While set, provider updates are stored but not published, so a drop
    /// shown optimistically doesn't flash back before the window manager
    /// reports it.
    private var isHoldingUpdates = false
    private var holdGeneration = 0
    /// Looks for a window manager again while none is running, e.g. when Barik
    /// starts before yabai at login or while yabai is restarting.
    private var providerSearchTimer: Timer?

    init() {
        provider = Self.runningProvider()
        if provider == nil {
            providerSearchTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) {
                [weak self] timer in
                guard let self, let provider = Self.runningProvider() else { return }
                timer.invalidate()
                self.providerSearchTimer = nil
                self.provider = provider
                self.startMonitoring()
            }
        }
        startMonitoring()
    }

    deinit {
        providerSearchTimer?.invalidate()
        stopMonitoring()
    }

    private static func runningProvider() -> AnySpacesProvider? {
        let runningApps = NSWorkspace.shared.runningApplications.compactMap {
            $0.localizedName?.lowercased()
        }
        if runningApps.contains("yabai") {
            return AnySpacesProvider(YabaiSpacesProvider())
        } else if runningApps.contains("aerospace") {
            return AnySpacesProvider(AerospaceSpacesProvider())
        }
        return nil
    }

    private func startMonitoring() {
        if let provider = provider {
            if provider.isEventBased {
                startMonitoringEventBasedProvider()
            } else {
                startMonitoringWithWorkspaceNotifications()
            }
        }
    }

    private func stopMonitoring() {
        if let provider = provider {
            if provider.isEventBased {
                stopMonitoringEventBasedProvider()
            } else {
                stopMonitoringWorkspaceNotifications()
            }
        }
    }

    private func startMonitoringWithWorkspaceNotifications() {
        let notificationCenter = NSWorkspace.shared.notificationCenter

        // Observe space changes
        let spaceObserver = notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.loadSpaces()
        }
        workspaceObservers.append(spaceObserver)

        // Observe application activation (may indicate space/window changes)
        let activateObserver = notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.loadSpaces()
        }
        workspaceObservers.append(activateObserver)

        // Observe application deactivation
        let deactivateObserver = notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.loadSpaces()
        }
        workspaceObservers.append(deactivateObserver)

        // Load initial state
        loadSpaces()
    }

    private func stopMonitoringWorkspaceNotifications() {
        let notificationCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    private func startMonitoringEventBasedProvider() {
        guard let provider = provider else { return }
        provider.spacesPublisher?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.handleSpaceEvent(event)
            }
            .store(in: &cancellables)
        provider.startObserving()
    }

    private func stopMonitoringEventBasedProvider() {
        provider?.stopObserving()
        cancellables.removeAll()
    }

    private func handleSpaceEvent(_ event: SpaceEvent) {
        switch event {
        case .initialState(let spaces):
            spacesById = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
            updatePublishedSpaces()
            refreshCanRearrange()
        case .focusChanged(let spaceId):
            for (id, space) in spacesById {
                let newFocused = id == spaceId
                if space.isFocused != newFocused {
                    spacesById[id]?.isFocused = newFocused
                }
            }
            updatePublishedSpaces()
        case .windowsUpdated(let spaceId, let windows):
            if spacesById[spaceId] != nil {
                spacesById[spaceId]?.windows = windows
            }
            updatePublishedSpaces()
        case .spaceCreated(let spaceId):
            spacesById[spaceId] = AnySpace(id: spaceId, isFocused: false, windows: [])
            updatePublishedSpaces()
        case .spaceDestroyed(let spaceId):
            spacesById.removeValue(forKey: spaceId)
            updatePublishedSpaces()
        }
    }

    private func updatePublishedSpaces() {
        guard !isHoldingUpdates else { return }
        let sortedSpaces = spacesById.values.sorted { lhs, rhs in
            if let l = Int(lhs.id), let r = Int(rhs.id) { return l < r }
            return lhs.id < rhs.id
        }
        if sortedSpaces != spaces {
            spaces = sortedSpaces
        }
    }

    private func loadSpaces() {
        DispatchQueue.global(qos: .background).async {
            let spaces = self.provider?.getSpacesWithWindows() ?? []
            DispatchQueue.main.async {
                self.spacesById = Dictionary(
                    uniqueKeysWithValues: spaces.map { ($0.id, $0) })
                self.updatePublishedSpaces()
                self.refreshCanRearrange()
            }
        }
    }

    private func refreshCanRearrange() {
        rearrangeQueue.async {
            let canRearrange = self.provider?.canRearrange() ?? false
            DispatchQueue.main.async {
                if self.canRearrange != canRearrange {
                    self.canRearrange = canRearrange
                }
            }
        }
    }

    func switchToSpace(_ space: AnySpace, needWindowFocus: Bool = false) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.provider?.focusSpace(
                spaceId: space.id, needWindowFocus: needWindowFocus)
        }
    }

    func switchToWindow(_ window: AnyWindow) {
        DispatchQueue.global(qos: .userInitiated).async {
            self.provider?.focusWindow(windowId: String(window.id))
        }
    }

    func moveWindow(_ window: AnyWindow, from source: AnySpace, to target: AnySpace) {
        guard source.id != target.id else { return }
        showOptimistically { spaces in
            for index in spaces.indices {
                if spaces[index].id == source.id {
                    spaces[index].windows.removeAll { $0.id == window.id }
                } else if spaces[index].id == target.id {
                    spaces[index].windows.append(window)
                }
            }
        }
        rearrange { provider in
            provider.moveWindow(windowId: String(window.id), toSpaceId: target.id)
        }
    }

    /// Swaps two spaces; the focused space keeps its focus wherever it goes.
    func swapSpaces(_ first: AnySpace, _ second: AnySpace) {
        guard first.id != second.id else { return }
        showOptimistically { spaces in
            for index in spaces.indices {
                if spaces[index].id == first.id {
                    spaces[index].windows = second.windows
                    spaces[index].isFocused = second.isFocused
                } else if spaces[index].id == second.id {
                    spaces[index].windows = first.windows
                    spaces[index].isFocused = first.isFocused
                }
            }
        }
        rearrange { provider in
            provider.swapSpaces(first.id, second.id)
        }
    }

    private func showOptimistically(_ change: (inout [AnySpace]) -> Void) {
        change(&spaces)
        holdGeneration += 1
        let generation = holdGeneration
        isHoldingUpdates = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard self.holdGeneration == generation else { return }
            self.isHoldingUpdates = false
            self.updatePublishedSpaces()
        }
    }

    private func rearrange(_ command: @escaping (AnySpacesProvider) -> Void) {
        rearrangeQueue.async {
            guard let provider = self.provider else { return }
            command(provider)
            // Event-based providers refresh themselves.
            if !provider.isEventBased {
                DispatchQueue.main.async { self.loadSpaces() }
            }
        }
    }
}

class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()
    private init() {}
    func icon(for appName: String) -> NSImage? {
        if let cached = cache.object(forKey: appName as NSString) {
            return cached
        }
        let workspace = NSWorkspace.shared
        if let app = workspace.runningApplications.first(where: {
            $0.localizedName == appName
        }),
            let bundleURL = app.bundleURL
        {
            let icon = workspace.icon(forFile: bundleURL.path)
            cache.setObject(icon, forKey: appName as NSString)
            return icon
        }
        return nil
    }
}
