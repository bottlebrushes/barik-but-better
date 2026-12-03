import Foundation

/// Runs script widget commands with `/bin/sh -c`. Foundation starts each
/// child as the leader of its own process group, so killing the group also
/// stops what the script started (pipelines, `sleep`, watchers).
enum ScriptProcess {
    /// Bytes of stderr kept for the error popup.
    static let stderrLimit = 4000

    static func make(_ command: String, environment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        process.standardInput = FileHandle.nullDevice
        return process
    }

    static func killGroup(of process: Process, signal: Int32 = SIGTERM) {
        let pid = process.processIdentifier
        if pid > 0 { kill(-pid, signal) }
    }

    /// Click actions: started without waiting; `completion` runs on the main
    /// queue once the command exits.
    static func runDetached(
        _ command: String, environment: [String: String], completion: @escaping () -> Void
    ) {
        let process = make(command, environment: environment)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            DispatchQueue.main.async(execute: completion)
        }
        do {
            try process.run()
        } catch {
            print("[script] could not run \(command): \(error)")
        }
    }

    /// Blocks until the command exits or `timeout` passes, then kills its
    /// whole process group. Call off the main thread.
    static func run(
        _ command: String, environment: [String: String], timeout: TimeInterval
    ) -> Result<Data, ScriptFailure> {
        let process = make(command, environment: environment)
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            return .failure(ScriptFailure(message: "Could not run the command", detail: "\(error)"))
        }

        let lock = NSLock()
        var timedOut = false
        let killer = DispatchWorkItem {
            lock.withLock { timedOut = true }
            killGroup(of: process, signal: SIGKILL)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Both pipes drain at once so a chatty stderr cannot stall the script.
        var errorOutput = Data()
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errorOutput = stderr.fileHandleForReading.readDataToEndOfFile()
            stderrDone.signal()
        }
        // EOF arrives once every process holding the pipe has exited, so a
        // background child that outlives the script runs into the timeout.
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        stderrDone.wait()
        process.waitUntilExit()
        killer.cancel()

        let detail = String(decoding: errorOutput.suffix(stderrLimit), as: UTF8.self)
        if lock.withLock({ timedOut }) {
            return .failure(
                ScriptFailure(message: "Timed out after \(Int(timeout)) s", detail: detail))
        }
        if process.terminationReason == .uncaughtSignal {
            return .failure(
                ScriptFailure(
                    message: "Killed by signal \(process.terminationStatus)", detail: detail))
        }
        if process.terminationStatus != 0 {
            return .failure(
                ScriptFailure(
                    message: "Exited with status \(process.terminationStatus)", detail: detail))
        }
        return .success(output)
    }
}

/// Keeps one stream command running and hands every stdout line to
/// `onLine`. When the command exits it starts again after 1 s, doubling up to
/// 60 s; a run that lasted a minute resets the delay. `restart()` kills the
/// current run and starts the next one at once.
final class ScriptStream {
    private let settings: ScriptWidgetSettings
    private let onLine: (Data) -> Void
    private let onExit: (ScriptFailure?) -> Void
    private let lock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var stopped = false
    private var restartRequested = false
    private var reason = "start"
    private var process: Process?

    /// `onExit` gets a failure when the command exits with an error and nil
    /// when it exits cleanly. Both callbacks run on the stream's thread.
    init(
        settings: ScriptWidgetSettings,
        onLine: @escaping (Data) -> Void,
        onExit: @escaping (ScriptFailure?) -> Void
    ) {
        self.settings = settings
        self.onLine = onLine
        self.onExit = onExit
    }

    func start() {
        let thread = Thread { [self] in loop() }
        thread.name = "script.\(settings.name)"
        thread.qualityOfService = .utility
        thread.start()
    }

    func stop() {
        let process = lock.withLock {
            stopped = true
            return self.process
        }
        if let process { ScriptProcess.killGroup(of: process) }
        wake.signal()
    }

    func restart(reason: String) {
        let process = lock.withLock {
            restartRequested = true
            self.reason = reason
            return self.process
        }
        if let process {
            ScriptProcess.killGroup(of: process)
        } else {
            wake.signal()
        }
    }

    private func loop() {
        var delay: TimeInterval = 1
        while !lock.withLock({ stopped }) {
            let startedAt = Date()
            runOnce()

            let restartNow = lock.withLock {
                defer { restartRequested = false }
                return restartRequested
            }
            if lock.withLock({ stopped }) { return }
            if restartNow {
                delay = 1
                continue
            }

            if Date().timeIntervalSince(startedAt) >= 60 { delay = 1 }
            _ = wake.wait(timeout: .now() + delay)
            delay = min(delay * 2, 60)
        }
    }

    private func runOnce() {
        let reason = lock.withLock {
            defer {
                self.reason = "restart"
                restartRequested = false
            }
            return self.reason
        }
        let process = ScriptProcess.make(
            settings.command, environment: settings.environment(reason: reason))
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let errorLock = NSLock()
        var errorOutput = Data()
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            errorLock.withLock {
                errorOutput.append(chunk)
                if errorOutput.count > ScriptProcess.stderrLimit {
                    errorOutput.removeFirst(errorOutput.count - ScriptProcess.stderrLimit)
                }
            }
        }

        let launchError: Error? = lock.withLock {
            guard !stopped else { return nil }
            do {
                try process.run()
                self.process = process
                return nil
            } catch {
                return error
            }
        }
        if let launchError {
            stderr.fileHandleForReading.readabilityHandler = nil
            onExit(ScriptFailure(message: "Could not run the command", detail: "\(launchError)"))
            return
        }
        guard lock.withLock({ self.process === process }) else {
            stderr.fileHandleForReading.readabilityHandler = nil
            return
        }

        let reader = stdout.fileHandleForReading
        var buffer = Data()
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) {
                    onLine(Data(line))
                }
            }
        }
        if buffer.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D && $0 != 0x0A }) {
            onLine(buffer)
        }
        // The command may have exited while a child it started keeps running.
        ScriptProcess.killGroup(of: process)
        process.waitUntilExit()
        stderr.fileHandleForReading.readabilityHandler = nil

        let killedOnPurpose = lock.withLock {
            self.process = nil
            return stopped || restartRequested
        }
        guard !killedOnPurpose else { return }

        let detail = errorLock.withLock { String(decoding: errorOutput, as: UTF8.self) }
        if process.terminationReason == .uncaughtSignal {
            onExit(ScriptFailure(message: "Killed by signal \(process.terminationStatus)", detail: detail))
        } else if process.terminationStatus != 0 {
            onExit(ScriptFailure(message: "Exited with status \(process.terminationStatus)", detail: detail))
        } else {
            onExit(nil)
        }
    }
}
