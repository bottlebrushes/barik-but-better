import AppKit
import Combine

class YabaiSpacesProvider: SpacesProvider, SwitchableSpacesProvider, EventBasedSpacesProvider,
    RearrangeableSpacesProvider
{
    typealias SpaceType = YabaiSpace
    let executablePath = ConfigManager.shared.config.yabai.path

    // MARK: - Event-Based Provider Support

    private let spacesSubject = PassthroughSubject<SpaceEvent, Never>()
    var spacesPublisher: AnyPublisher<SpaceEvent, Never> {
        spacesSubject.eraseToAnyPublisher()
    }

    /// yabai events that can change what the bar shows. Moving a window to
    /// another space has no event of its own; the focus change, the re-tile
    /// (`window_resized` when the remaining window keeps its origin) or the
    /// Mission Control exit that comes with it triggers the refresh.
    private static let signalEvents = [
        "space_changed", "space_created", "space_destroyed", "display_changed",
        "window_created", "window_destroyed", "window_focused", "window_moved",
        "window_resized", "window_minimized", "window_deminimized",
        "application_front_switched", "application_hidden", "application_visible",
        "application_terminated", "mission_control_exit", "system_woke",
    ]

    private let socketPath = "/tmp/barik-yabai.sock"
    private var isObserving = false
    private let socketQueue = DispatchQueue(label: "com.barik.yabai.socket", qos: .userInitiated)
    private let refreshQueue = DispatchQueue(label: "com.barik.yabai.refresh", qos: .userInitiated)
    /// The listening socket and the file it is bound to; only touched on `socketQueue`.
    private var listenerFd: Int32 = -1
    private var listenerFile: (device: dev_t, inode: ino_t)?
    /// The yabai process holding Barik's signals; only touched on `socketQueue`.
    private var signalledYabaiPid: pid_t = 0
    /// Only touched on `refreshQueue`.
    private var isRefreshQueued = false
    private var followUpRefresh: DispatchWorkItem?

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        refreshSpaces()
        socketQueue.async { [weak self] in self?.runSocketListener() }
    }

    /// Receives yabai's signals for the rest of Barik's life. Before each wait
    /// it checks that signals can still arrive: another Barik may have taken
    /// or removed the socket file, and a restarted yabai forgets its signals.
    private func runSocketListener() {
        var buffer = [CChar](repeating: 0, count: 1024)
        while true {
            if socketFileNeedsRebinding() { bindListener() }
            if signalledYabaiPid == 0 || kill(signalledYabaiPid, 0) != 0 { registerSignals() }
            guard listenerFd >= 0 else {
                sleep(5)
                continue
            }

            var listener = pollfd(fd: listenerFd, events: Int16(POLLIN), revents: 0)
            guard poll(&listener, 1, 5_000) > 0 else { continue }
            let client = accept(listenerFd, nil, nil)
            guard client >= 0 else { continue }
            let count = recv(client, &buffer, buffer.count - 1, 0)
            close(client)
            guard count > 0 else { continue }
            buffer[count] = 0
            handleSocketMessage(
                String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Whether the socket file is missing or no longer this listener's. A file
    /// another live listener answers on is left alone.
    private func socketFileNeedsRebinding() -> Bool {
        guard let listenerFile else { return true }
        var file = stat()
        if stat(socketPath, &file) == 0, file.st_dev == listenerFile.device,
            file.st_ino == listenerFile.inode
        {
            return false
        }
        return !isListening(on: socketPath)
    }

    private func bindListener() {
        if listenerFd >= 0 {
            close(listenerFd)
            listenerFd = -1
            listenerFile = nil
        }
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var file = stat()
        guard withUnixAddress(socketPath, { bind(fd, $0, $1) }) == 0,
            listen(fd, SOMAXCONN) == 0,
            stat(socketPath, &file) == 0
        else {
            print("Failed to listen on \(socketPath): \(String(cString: strerror(errno)))")
            close(fd)
            return
        }
        listenerFd = fd
        listenerFile = (file.st_dev, file.st_ino)
    }

    /// Tells yabai to report its events to the socket. Labelled signals
    /// replace earlier ones with the same label, so registering again after a
    /// yabai restart, or next to the same lines in a yabairc, adds no duplicates.
    private func registerSignals() {
        signalledYabaiPid = 0
        guard
            let yabai = NSWorkspace.shared.runningApplications.first(where: {
                $0.localizedName?.lowercased() == "yabai"
            })
        else { return }
        for event in Self.signalEvents {
            let message = event == "space_changed" ? "\(event):$YABAI_SPACE_INDEX" : event
            let action = "echo \"\(message)\" | nc -U \(socketPath) >/dev/null 2>&1"
            let added = runYabaiCommand(arguments: [
                "-m", "signal", "--add", "label=barik_\(event)", "event=\(event)",
                "action=\(action)",
            ])
            // yabai may not be accepting commands yet; try again on the next pass.
            guard added != nil else { return }
        }
        signalledYabaiPid = yabai.processIdentifier
        refreshSpaces()
    }

    private func handleSocketMessage(_ message: String) {
        // Show a space switch at once; the refresh fills in its windows, whose
        // visibility yabai only reports while a space is visible.
        let parts = message.split(separator: ":", maxSplits: 1)
        if parts.count == 2, parts[0] == "space_changed" {
            let index = String(parts[1])
            DispatchQueue.main.async { self.spacesSubject.send(.focusChanged(index)) }
        }
        refreshSpaces()
    }

    /// Refreshes now, folding in events that arrive while a refresh is already
    /// queued, and once more after a burst of events settles. Apps that hide a
    /// window instead of closing it (Bitwarden, Electron apps) send no event
    /// for the hide, and the focus change they cause arrives while the window
    /// still reports visible. Rearranging also sends no event of its own.
    private func refreshSpaces() {
        refreshQueue.async { [weak self] in
            guard let self else { return }
            if !self.isRefreshQueued {
                self.isRefreshQueued = true
                self.refreshQueue.async {
                    self.isRefreshQueued = false
                    self.publishSpaces()
                }
            }
            self.followUpRefresh?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.publishSpaces() }
            self.followUpRefresh = work
            self.refreshQueue.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
    }

    private func publishSpaces() {
        guard let spaces = getSpacesWithWindows() else { return }
        let anySpaces = spaces.map { AnySpace($0) }
        DispatchQueue.main.async {
            self.spacesSubject.send(.initialState(anySpaces))
        }
    }

    // MARK: - Original Provider Methods

    private func runYabaiCommand(arguments: [String]) -> Data? {
        SubprocessRunner.output(executablePath, arguments: arguments)
    }

    private func fetchSpaces() -> [YabaiSpace]? {
        guard
            let data = runYabaiCommand(arguments: ["-m", "query", "--spaces"])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            let spaces = try decoder.decode([YabaiSpace].self, from: data)
            return spaces
        } catch {
            print("Decode yabai spaces error: \(error)")
            return nil
        }
    }

    private func fetchWindows() -> [YabaiWindow]? {
        guard
            let data = runYabaiCommand(arguments: ["-m", "query", "--windows"])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            let windows = try decoder.decode([YabaiWindow].self, from: data)
            return windows
        } catch {
            print("Decode yabai windows error: \(error)")
            return nil
        }
    }

    func getSpacesWithWindows() -> [YabaiSpace]? {
        guard let spaces = fetchSpaces(), let windows = fetchWindows() else {
            return nil
        }
        // Apps that keep a window alive after it is closed (e.g. Bitwarden,
        // Electron apps) send no window_destroyed, and yabai keeps listing the
        // window. The window server knows it is no longer on any space.
        let filteredWindows = windows.filter {
            !($0.isHidden || $0.isFloating || $0.isSticky)
                && ($0.isMinimized || windowIsOrderedIn?($0.id) ?? true)
        }
        var spaceDict = [Int: YabaiSpace]()
        for space in spaces {
            spaceDict[space.id] = space
        }
        for window in filteredWindows {
            if var space = spaceDict[window.spaceId] {
                space.windows.append(window)
                spaceDict[window.spaceId] = space
            }
        }
        var resultSpaces = Array(spaceDict.values)
        for i in 0..<resultSpaces.count {
            resultSpaces[i].windows.sort { $0.stackIndex < $1.stackIndex }
        }
        return resultSpaces
    }

    func focusSpace(spaceId: String, needWindowFocus: Bool) {
        _ = runYabaiCommand(arguments: ["-m", "space", "--focus", spaceId])
        if !needWindowFocus { return }

        refreshQueue.asyncAfter(
            deadline: .now() + 0.1
        ) { [weak self] in
            guard let self = self else { return }
            if let spaces = self.getSpacesWithWindows() {
                if let space = spaces.first(where: { $0.id == Int(spaceId) }) {
                    let hasFocused = space.windows.contains { $0.isFocused }
                    if !hasFocused, let firstWindow = space.windows.first {
                        _ = self.runYabaiCommand(arguments: [
                            "-m", "window", "--focus", String(firstWindow.id),
                        ])
                    }
                }
            }
        }
    }

    /// yabai can't focus a window it has no accessibility reference to (some
    /// apps' windows, e.g. WhatsApp's, after yabai restarts); opening the app
    /// brings it forward and macOS switches to its space instead.
    func focusWindow(windowId: String) {
        guard runYabaiCommand(arguments: ["-m", "window", "--focus", windowId]) == nil,
            let id = Int(windowId),
            let pid = fetchWindows()?.first(where: { $0.id == id })?.pid,
            let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL
        else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration)
    }

    // MARK: - Rearranging

    /// yabai v7.1.25 moves windows between spaces with SkyLight's bridged
    /// window-management operation, which works with SIP enabled. Older
    /// releases need the scripting addition for it on every macOS this app
    /// runs on (their `workspace_use_macos_space_workaround` covers 14.5+).
    /// Only read on the caller's serial queue.
    private lazy var movesWindowsWithoutScriptingAddition: Bool = {
        guard let data = runYabaiCommand(arguments: ["--version"]),
            let output = String(data: data, encoding: .utf8),
            let range = output.range(of: #"\d+(\.\d+)*"#, options: .regularExpression)
        else { return false }
        let version = output[range].split(separator: ".").compactMap { Int($0) }
        return !version.lexicographicallyPrecedes([7, 1, 25])
    }()

    /// Whether yabai's scripting addition is running inside Dock.app. The
    /// payload listens on this socket only while it is loaded, so a
    /// successful connect is the same check yabai itself relies on.
    private func isScriptingAdditionLoaded() -> Bool {
        let user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        return isListening(on: "/tmp/yabai-sa_\(user).socket")
    }

    func canRearrange() -> Bool {
        movesWindowsWithoutScriptingAddition || isScriptingAdditionLoaded()
    }

    func moveWindow(windowId: String, toSpaceId: String) {
        _ = runYabaiCommand(arguments: ["-m", "window", windowId, "--space", toSpaceId])
        refreshSpaces()
    }

    /// `space --swap` reorders spaces through the scripting addition. Without
    /// it, the two spaces exchange their windows instead, which looks the
    /// same in the bar.
    func swapSpaces(_ firstSpaceId: String, _ secondSpaceId: String) {
        if isScriptingAdditionLoaded() {
            _ = runYabaiCommand(arguments: ["-m", "space", firstSpaceId, "--swap", secondSpaceId])
        } else if movesWindowsWithoutScriptingAddition {
            exchangeWindows(firstSpaceId, secondSpaceId)
        }
        refreshSpaces()
    }

    private func exchangeWindows(_ firstSpaceId: String, _ secondSpaceId: String) {
        guard let first = Int(firstSpaceId), let second = Int(secondSpaceId),
            let spaces = fetchSpaces(), let windows = fetchWindows()
        else { return }
        // Sticky windows are on every space already.
        let movable = windows.filter { !$0.isSticky }
        let firstWindows = movable.filter { $0.spaceId == first }
        let secondWindows = movable.filter { $0.spaceId == second }

        for window in firstWindows {
            _ = runYabaiCommand(arguments: ["-m", "window", String(window.id), "--space", secondSpaceId])
        }
        for window in secondWindows {
            _ = runYabaiCommand(arguments: ["-m", "window", String(window.id), "--space", firstSpaceId])
        }

        // `space --swap` takes the focused space along; follow its windows
        // the same way.
        guard let focusedSpace = spaces.first(where: \.isFocused)?.id,
            focusedSpace == first || focusedSpace == second
        else { return }
        if let focusedWindow = (firstWindows + secondWindows).first(where: \.isFocused) {
            _ = runYabaiCommand(arguments: ["-m", "window", "--focus", String(focusedWindow.id)])
        } else {
            let destination = focusedSpace == first ? secondSpaceId : firstSpaceId
            _ = runYabaiCommand(arguments: ["-m", "space", "--focus", destination])
        }
    }
}

/// Calls `body` with `path` as the address that Unix socket calls take.
private func withUnixAddress<T>(
    _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T
) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathSize = MemoryLayout.size(ofValue: addr.sun_path)
    path.withCString { ptr in
        withUnsafeMutablePointer(to: &addr.sun_path) { pathPtr in
            let pathBytes = UnsafeMutableRawPointer(pathPtr)
                .assumingMemoryBound(to: CChar.self)
            strncpy(pathBytes, ptr, pathSize - 1)
        }
    }
    return withUnsafePointer(to: &addr) { addrPtr in
        addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
}

/// Whether a process accepts connections on the Unix socket at `path`.
private func isListening(on path: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return withUnixAddress(path) { connect(fd, $0, $1) } == 0
}

/// SkyLight's `SLSWindowIsOrderedIn`, resolved at runtime: whether a window is
/// open on some space rather than closed by an app that keeps it alive. Nil
/// when the symbol is unavailable.
private let windowIsOrderedIn: ((Int) -> Bool)? = {
    typealias ConnectionFn = @convention(c) () -> Int32
    typealias OrderedInFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<UInt8>) -> Int32
    guard
        let skyLight = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
        let connectionSym = dlsym(skyLight, "SLSMainConnectionID"),
        let orderedInSym = dlsym(skyLight, "SLSWindowIsOrderedIn")
    else { return nil }
    let connection = unsafeBitCast(connectionSym, to: ConnectionFn.self)()
    let orderedIn = unsafeBitCast(orderedInSym, to: OrderedInFn.self)
    return { windowId in
        var value: UInt8 = 0
        return orderedIn(connection, UInt32(windowId), &value) == 0 && value != 0
    }
}()
