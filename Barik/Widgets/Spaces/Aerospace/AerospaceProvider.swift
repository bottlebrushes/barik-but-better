import Foundation

class AerospaceSpacesProvider: SpacesProvider, SwitchableSpacesProvider,
    RearrangeableSpacesProvider
{
    typealias SpaceType = AeroSpace
    let executablePath = ConfigManager.shared.config.aerospace.path

    func getSpacesWithWindows() -> [AeroSpace]? {
        guard var spaces = fetchSpaces(), let windows = fetchWindows() else {
            return nil
        }
        if let focusedSpace = fetchFocusedSpace() {
            for i in 0..<spaces.count {
                spaces[i].isFocused = (spaces[i].id == focusedSpace.id)
            }
        }
        let focusedWindow = fetchFocusedWindow()
        var spaceDict = Dictionary(
            uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        for window in windows {
            var mutableWindow = window
            if let focused = focusedWindow, window.id == focused.id {
                mutableWindow.isFocused = true
            }
            if let ws = mutableWindow.workspace, !ws.isEmpty {
                if var space = spaceDict[ws] {
                    space.windows.append(mutableWindow)
                    spaceDict[ws] = space
                }
            } else if let focusedSpace = fetchFocusedSpace() {
                if var space = spaceDict[focusedSpace.id] {
                    space.windows.append(mutableWindow)
                    spaceDict[focusedSpace.id] = space
                }
            }
        }
        var resultSpaces = Array(spaceDict.values)
        for i in 0..<resultSpaces.count {
            resultSpaces[i].windows.sort { $0.id < $1.id }
        }
        return resultSpaces
    }

    func focusSpace(spaceId: String, needWindowFocus: Bool) {
        _ = runAerospaceCommand(arguments: ["workspace", spaceId])
    }

    func focusWindow(windowId: String) {
        _ = runAerospaceCommand(arguments: ["focus", "--window-id", windowId])
    }

    func canRearrange() -> Bool {
        true
    }

    func moveWindow(windowId: String, toSpaceId: String) {
        _ = runAerospaceCommand(arguments: [
            "move-node-to-workspace", "--window-id", windowId, toSpaceId,
        ])
    }

    /// AeroSpace has no command to swap workspaces, so the two workspaces
    /// exchange their windows.
    func swapSpaces(_ firstSpaceId: String, _ secondSpaceId: String) {
        guard let windows = fetchWindows() else { return }
        let focusedSpace = fetchFocusedSpace()?.id
        let focusedWindow = fetchFocusedWindow()
        let firstWindows = windows.filter { $0.workspace == firstSpaceId }
        let secondWindows = windows.filter { $0.workspace == secondSpaceId }
        for window in firstWindows {
            moveWindow(windowId: String(window.id), toSpaceId: secondSpaceId)
        }
        for window in secondWindows {
            moveWindow(windowId: String(window.id), toSpaceId: firstSpaceId)
        }

        // Follow the focused workspace's windows, as a real swap would.
        guard let focusedSpace,
            focusedSpace == firstSpaceId || focusedSpace == secondSpaceId
        else { return }
        if let focusedWindow,
            (firstWindows + secondWindows).contains(where: { $0.id == focusedWindow.id })
        {
            focusWindow(windowId: String(focusedWindow.id))
        } else {
            focusSpace(
                spaceId: focusedSpace == firstSpaceId ? secondSpaceId : firstSpaceId,
                needWindowFocus: false)
        }
    }

    private func runAerospaceCommand(arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            print("Aerospace error: \(error)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    private func fetchSpaces() -> [AeroSpace]? {
        guard
            let data = runAerospaceCommand(arguments: [
                "list-workspaces", "--all", "--json",
            ])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([AeroSpace].self, from: data)
        } catch {
            print("Decode spaces error: \(error)")
            return nil
        }
    }

    private func fetchWindows() -> [AeroWindow]? {
        guard
            let data = runAerospaceCommand(arguments: [
                "list-windows", "--all", "--json", "--format",
                "%{window-id} %{app-name} %{window-title} %{workspace}",
            ])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([AeroWindow].self, from: data)
        } catch {
            print("Decode windows error: \(error)")
            return nil
        }
    }

    private func fetchFocusedSpace() -> AeroSpace? {
        guard
            let data = runAerospaceCommand(arguments: [
                "list-workspaces", "--focused", "--json",
            ])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([AeroSpace].self, from: data).first
        } catch {
            print("Decode focused space error: \(error)")
            return nil
        }
    }

    private func fetchFocusedWindow() -> AeroWindow? {
        guard
            let data = runAerospaceCommand(arguments: [
                "list-windows", "--focused", "--json",
            ])
        else {
            return nil
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([AeroWindow].self, from: data).first
        } catch {
            print("Decode focused window error: \(error)")
            return nil
        }
    }
}
