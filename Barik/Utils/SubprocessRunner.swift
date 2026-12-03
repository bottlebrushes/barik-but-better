import Foundation

/// Runs external commands without letting them block Barik.
///
/// A command's standard output and standard error are read while it runs, so output larger than a pipe's buffer
/// cannot block it. A command that runs longer than its timeout is terminated, then killed if it ignores that. A
/// process the command leaves running that keeps its output open cannot hold the caller either.
enum SubprocessRunner {
    /// How a command ended and what it printed.
    struct Result {
        let status: Int32
        let terminationReason: Process.TerminationReason
        /// The command ran longer than its timeout and was stopped.
        let timedOut: Bool
        let standardOutput: Data
        let standardError: Data

        /// The command exited by itself with status 0.
        var succeeded: Bool {
            !timedOut && terminationReason == .exit && status == 0
        }

        /// Why the command did not succeed, with what it wrote to standard error.
        var failureDescription: String {
            let reason: String
            if timedOut {
                reason = "timed out"
            } else if terminationReason == .uncaughtSignal {
                reason = "killed by signal \(status)"
            } else {
                reason = "exited with status \(status)"
            }
            let message = String(decoding: standardError, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return message.isEmpty ? reason : "\(reason): \(message)"
        }
    }

    /// Seconds a command has by default, enough for a window manager query on a busy system.
    static let defaultTimeout: TimeInterval = 3
    /// Seconds a terminated command has to exit before it is killed.
    private static let killGracePeriod: TimeInterval = 1
    /// Seconds to wait, after the command exits, for the end of its output, which a process it left running could
    /// keep open.
    private static let outputGracePeriod: TimeInterval = 0.5

    /// Runs a command and waits for it to exit or time out. Returns nil when it cannot be started.
    ///
    /// Blocks the calling thread for up to `timeout` plus a few seconds, so it must not be called on the main thread.
    static func run(
        _ executablePath: String, arguments: [String] = [], timeout: TimeInterval = defaultTimeout
    ) -> Result? {
        assert(!Thread.isMainThread, "SubprocessRunner.run blocks; call it off the main thread")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            print("\(describe(executablePath, arguments)): \(error.localizedDescription)")
            return nil
        }

        let output = PipeCollector(outputPipe)
        let errorOutput = PipeCollector(errorPipe)

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + killGracePeriod) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                exited.wait()
            }
        }

        let outputDeadline = DispatchTime.now() + outputGracePeriod
        return Result(
            status: process.terminationStatus,
            terminationReason: process.terminationReason,
            timedOut: timedOut,
            standardOutput: output.finish(by: outputDeadline),
            standardError: errorOutput.finish(by: outputDeadline))
    }

    /// Runs a command and returns its standard output, or nil when it cannot be started, times out, or exits with a
    /// nonzero status, which is printed with its standard error.
    ///
    /// Blocks the calling thread like `run`, so it must not be called on the main thread.
    static func output(
        _ executablePath: String, arguments: [String] = [], timeout: TimeInterval = defaultTimeout
    ) -> Data? {
        guard let result = run(executablePath, arguments: arguments, timeout: timeout) else {
            return nil
        }
        guard result.succeeded else {
            print("\(describe(executablePath, arguments)): \(result.failureDescription)")
            return nil
        }
        return result.standardOutput
    }

    /// Starts a command meant to keep running after Barik quits, such as the update script, without waiting for it
    /// or reading its output. Throws when it cannot be started.
    static func launchDetached(_ executableURL: URL, arguments: [String] = []) throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private static func describe(_ executablePath: String, _ arguments: [String]) -> String {
        ([executablePath] + arguments).joined(separator: " ")
    }
}

/// Reads a pipe as data arrives, on Foundation's own queue, until the end of the output.
private final class PipeCollector {
    private let handle: FileHandle
    private let lock = NSLock()
    private var data = Data()
    private let reachedEnd = DispatchSemaphore(value: 0)

    init(_ pipe: Pipe) {
        handle = pipe.fileHandleForReading
        // The handler keeps the collector alive until it is removed, at the end of the output or in `finish`.
        handle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self.reachedEnd.signal()
            } else {
                self.lock.withLock { self.data.append(chunk) }
            }
        }
    }

    /// Waits until `deadline` for the end of the output, then stops reading and returns what was read.
    func finish(by deadline: DispatchTime) -> Data {
        if reachedEnd.wait(timeout: deadline) == .timedOut {
            handle.readabilityHandler = nil
        }
        return lock.withLock { data }
    }
}
