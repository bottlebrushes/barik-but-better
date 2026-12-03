import Combine
import Foundation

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

    private var socketFileDescriptor: Int32 = -1
    private var socketPath = "/tmp/barik-yabai.sock"
    private var isObserving = false
    private var socketQueue = DispatchQueue(label: "com.barik.yabai.socket", qos: .userInitiated)
    private var refreshQueue = DispatchQueue(label: "com.barik.yabai.refresh", qos: .userInitiated)
    /// Pending trailing refresh; only touched on `socketQueue`.
    private var followUpRefresh: DispatchWorkItem?

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true

        // Send initial state asynchronously to avoid blocking main thread
        refreshQueue.async { [weak self] in
            guard let self = self else { return }
            if let spaces = self.getSpacesWithWindows() {
                let anySpaces = spaces.map { AnySpace($0) }
                DispatchQueue.main.async {
                    self.spacesSubject.send(.initialState(anySpaces))
                }
            }
        }

        // Start socket listener
        socketQueue.async { [weak self] in
            self?.startSocketListener()
        }
    }

    func stopObserving() {
        isObserving = false
        if socketFileDescriptor >= 0 {
            close(socketFileDescriptor)
            socketFileDescriptor = -1
        }
        unlink(socketPath)
    }

    private func startSocketListener() {
        // Remove existing socket file
        unlink(socketPath)

        // Create Unix domain socket (SOCK_STREAM for nc -U compatibility)
        socketFileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFileDescriptor >= 0 else {
            print("Failed to create socket")
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathSize = MemoryLayout.size(ofValue: addr.sun_path)
        socketPath.withCString { ptr in
            withUnsafeMutablePointer(to: &addr.sun_path) { pathPtr in
                let pathBytes = UnsafeMutableRawPointer(pathPtr)
                    .assumingMemoryBound(to: CChar.self)
                strncpy(pathBytes, ptr, pathSize - 1)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { addrPtr in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                bind(socketFileDescriptor, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        guard bindResult >= 0 else {
            print("Failed to bind socket: \(String(cString: strerror(errno)))")
            close(socketFileDescriptor)
            socketFileDescriptor = -1
            return
        }

        // Listen for incoming connections
        guard listen(socketFileDescriptor, 5) >= 0 else {
            print("Failed to listen on socket: \(String(cString: strerror(errno)))")
            close(socketFileDescriptor)
            socketFileDescriptor = -1
            return
        }

        // Accept connections and read messages
        var buffer = [CChar](repeating: 0, count: 1024)
        while isObserving && socketFileDescriptor >= 0 {
            let clientFd = accept(socketFileDescriptor, nil, nil)
            if clientFd >= 0 {
                let bytesRead = recv(clientFd, &buffer, buffer.count - 1, 0)
                if bytesRead > 0 {
                    buffer[bytesRead] = 0
                    let message = String(cString: buffer)
                    handleSocketMessage(message.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                close(clientFd)
            }
        }
    }

    private func handleSocketMessage(_ message: String) {
        // Parse message format: "event_type:data" or just "event_type"
        let parts = message.split(separator: ":", maxSplits: 1)
        let eventType = String(parts[0])
        let data = parts.count > 1 ? String(parts[1]) : nil

        switch eventType {
        case "space_changed":
            if let spaceId = data {
                spacesSubject.send(.focusChanged(spaceId))
            }
            // Window visibility is only known for visible spaces (see
            // getSpacesWithWindows), so refresh the windows of the space that
            // just became visible.
            refreshSpaces()

        case "window_focused", "window_created", "window_destroyed", "window_moved":
            // For window events, refresh via serial queue to avoid concurrent getSpacesWithWindows calls
            refreshSpaces()

        case "space_created":
            if let spaceId = data {
                spacesSubject.send(.spaceCreated(spaceId))
            } else {
                refreshSpaces()
            }

        case "space_destroyed":
            if let spaceId = data {
                spacesSubject.send(.spaceDestroyed(spaceId))
            } else {
                refreshSpaces()
            }

        default:
            // Unknown event, refresh all
            refreshSpaces()
        }
    }

    /// Called on `socketQueue` for every yabai event.
    private func refreshSpaces() {
        refreshQueue.async { [weak self] in self?.publishSpaces() }

        // Apps that hide a window instead of closing it (Bitwarden, Electron
        // apps) send no event for the hide; the focus change they cause
        // arrives while the window still reports visible. Refresh once more
        // after the burst of events settles.
        followUpRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.publishSpaces() }
        followUpRefresh = work
        refreshQueue.asyncAfter(deadline: .now() + 0.5, execute: work)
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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            print("Yabai error: \(error)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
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
        // A window on a visible space that is neither visible nor minimized
        // was closed by an app that keeps it alive (e.g. Bitwarden, Electron
        // apps), which sends no window_destroyed. Windows on other spaces
        // always report is-visible false, so only judge visible spaces.
        let visibleSpaceIds = Set(spaces.filter(\.isVisible).map(\.id))
        let filteredWindows = windows.filter {
            !($0.isHidden || $0.isFloating || $0.isSticky)
                && ($0.isVisible || $0.isMinimized || !visibleSpaceIds.contains($0.spaceId))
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

    func focusWindow(windowId: String) {
        _ = runYabaiCommand(arguments: ["-m", "window", "--focus", windowId])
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
        let path = "/tmp/yabai-sa_\(user).socket"

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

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
        let result = withUnsafePointer(to: &addr) { addrPtr in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return result == 0
    }

    func canRearrange() -> Bool {
        movesWindowsWithoutScriptingAddition || isScriptingAdditionLoaded()
    }

    func moveWindow(windowId: String, toSpaceId: String) {
        _ = runYabaiCommand(arguments: ["-m", "window", windowId, "--space", toSpaceId])
        refreshAfterRearranging()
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
        refreshAfterRearranging()
    }

    /// Rearranging may send no yabai event, and windows move asynchronously:
    /// refresh now and once more after the move settles.
    private func refreshAfterRearranging() {
        refreshQueue.async { [weak self] in self?.publishSpaces() }
        refreshQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.publishSpaces()
        }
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
