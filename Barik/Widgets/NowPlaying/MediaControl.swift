import Foundation

// MARK: - media-control Payload

/// The now playing information reported by `media-control` (https://github.com/ungive/media-control).
///
/// macOS 15.4 restricted the MediaRemote framework to Apple's apps; media-control reads it through a helper, so it
/// covers every player that reports to Now Playing in Control Center, browsers included.
struct MediaControlPayload: Decodable, Equatable {
    struct Command: Decodable, Equatable {
        let id: Int
        let enabled: Bool?
    }

    let title: String?
    let artist: String?
    let album: String?
    let playing: Bool?
    let playbackRate: Double?
    let bundleIdentifier: String?
    /// Set for players running inside another app, such as web content inside a browser.
    let parentApplicationBundleIdentifier: String?
    // Read with `--micros`: the default `timestamp` is an ISO 8601 date with whole seconds, which would make the
    // estimated position drift by up to a second.
    let elapsedTimeMicros: Double?
    let durationMicros: Double?
    let timestampEpochMicros: Double?
    let supportedCommands: [Command]?

    /// The MediaRemote command that seeks to a position.
    private static let seekCommandID = 24

    /// Whether the player accepts `media-control seek`; live streams and some web players do not.
    var canSeek: Bool {
        supportedCommands?.contains { $0.id == Self.seekCommandID && $0.enabled != false } ?? false
    }

    /// Identifies the track, so the artwork is fetched again only when it changes.
    /// `contentItemIdentifier` is not used because it changes on every play/pause of the same track.
    var trackKey: String {
        [bundleIdentifier, title, artist, album].map { $0 ?? "" }.joined(separator: "\u{1f}")
    }

    /// Builds the song model; `nil` when nothing with a title is playing.
    func song(artworkURL: URL?) -> NowPlayingSong? {
        guard let title, !title.isEmpty else { return nil }
        return NowPlayingSong(
            bundleIdentifier: parentApplicationBundleIdentifier ?? bundleIdentifier,
            state: playing == true ? .playing : .paused,
            title: title,
            artist: artist ?? "",
            albumArtURL: artworkURL,
            duration: durationMicros.map { $0 / 1_000_000 },
            elapsedTime: elapsedTimeMicros.map { $0 / 1_000_000 },
            elapsedTimeMeasuredAt: timestampEpochMicros.map {
                Date(timeIntervalSince1970: $0 / 1_000_000)
            } ?? Date(),
            playbackRate: playbackRate ?? 1,
            canSeek: canSeek
        )
    }
}

// MARK: - media-control Process

/// Runs `media-control stream` and its one-shot commands.
final class MediaControl {
    /// Homebrew installs media-control in one of these locations.
    private static let defaultLocations = [
        "/opt/homebrew/bin/media-control", "/usr/local/bin/media-control",
    ]
    /// Seconds before starting the stream again after it exits.
    private static let restartDelay: TimeInterval = 5
    /// Seconds after which a one-shot command is stopped, so a hung media-control does not hold its caller.
    private static let commandTimeout: TimeInterval = 5
    /// Seconds a terminated process has to exit before it is killed.
    private static let killGracePeriod: TimeInterval = 2
    /// A stream update is a few kilobytes without artwork; a longer line is not an update and is not kept in memory.
    private static let lineLimit = 1_000_000

    /// The configured path when it is executable, otherwise the first Homebrew location that is.
    static func executableURL(configuredPath: String?) -> URL? {
        let configured = configuredPath.map { ($0 as NSString).expandingTildeInPath }
        return ([configured].compactMap { $0 } + defaultLocations)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    let executableURL: URL
    private let onPayload: (MediaControlPayload?) -> Void
    private let onUnavailable: () -> Void
    private var process: Process?
    private var buffer = Data()
    private var stopped = true

    /// - Parameters:
    ///   - onPayload: Called on the main queue with each update; `nil` means nothing is playing.
    ///   - onUnavailable: Called on the main queue when the stream exited and the executable is gone.
    init(
        executableURL: URL,
        onPayload: @escaping (MediaControlPayload?) -> Void,
        onUnavailable: @escaping () -> Void
    ) {
        self.executableURL = executableURL
        self.onPayload = onPayload
        self.onUnavailable = onUnavailable
    }

    /// Starts streaming, restarting media-control whenever it exits.
    func start() {
        stopped = false
        launch()
    }

    func stop() {
        stopped = true
        if let process {
            self.process = nil
            Self.terminate(process)
        }
        buffer.removeAll()
    }

    /// Starts the stream again, as it can stop reporting after the Mac sleeps without exiting.
    func restart() {
        guard !stopped else { return }
        stop()
        start()
    }

    private func launch() {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["stream", "--no-diff", "--no-artwork", "--micros"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            // At the end of the output the handler is called repeatedly with no data until it is removed.
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                // A replaced stream may still print, which must not mix with the current one.
                guard let self, let process, self.process === process else { return }
                self.receive(data)
            }
        }
        process.terminationHandler = { [weak self] exited in
            DispatchQueue.main.async {
                // A stream replaced by `restart()` or ended by `stop()` is not started again.
                guard let self, self.process === exited else { return }
                self.relaunchLater()
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            print("Could not start media-control: \(error)")
            pipe.fileHandleForReading.readabilityHandler = nil
            relaunchLater()
        }
    }

    private func relaunchLater() {
        process = nil
        buffer.removeAll()
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            stopped = true
            onUnavailable()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restartDelay) { [weak self] in
            guard let self, !self.stopped, self.process == nil else { return }
            self.launch()
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let message = try? JSONDecoder().decode(StreamMessage.self, from: line) else {
                continue
            }
            onPayload(message.payload.title == nil ? nil : message.payload)
        }
        if buffer.count > Self.lineLimit, let overflowing = process {
            print("media-control printed a line over \(Self.lineLimit) bytes; restarting it")
            // Clearing the process first makes its remaining output and its exit ignored.
            process = nil
            Self.terminate(overflowing)
            relaunchLater()
        }
    }

    private struct StreamMessage: Decodable {
        let payload: MediaControlPayload
    }

    // MARK: One-shot Commands

    /// Whether media-control can read Now Playing on this macOS version. Blocks; call off the main thread.
    static func isFunctional(at executableURL: URL) -> Bool {
        run(executableURL, ["test"])?.status == 0
    }

    /// Fetches the current artwork, which the stream omits so it is not sent with every update, with the key of
    /// the track it belongs to, as the track can change between a stream update and `get`.
    /// Blocks; call off the main thread.
    static func fetchArtwork(at executableURL: URL) -> (
        trackKey: String, artwork: (data: Data, fileExtension: String)?
    )? {
        guard let result = run(executableURL, ["get"]), result.status == 0,
            let payload = try? JSONDecoder().decode(MediaControlPayload.self, from: result.output),
            let json = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any]
        else {
            return nil
        }
        guard let base64 = json["artworkData"] as? String,
            let data = Data(base64Encoded: base64)
        else {
            return (payload.trackKey, nil)
        }
        let fileExtension = (json["artworkMimeType"] as? String) == "image/png" ? "png" : "jpg"
        return (payload.trackKey, (data, fileExtension))
    }

    /// Sends a playback command, such as `toggle-play-pause`, without waiting for it.
    static func send(at executableURL: URL, _ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = run(executableURL, arguments)
        }
    }

    /// Runs media-control to completion, stopping it after `commandTimeout`. Blocks.
    private static func run(_ executableURL: URL, _ arguments: [String]) -> (
        status: Int32, output: Data
    )? {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        stop(process, after: commandTimeout)
        // media-control replaces itself with the helper process, so the output ends when it exits.
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    /// Terminates the process after `delay` seconds if it still runs.
    private static func stop(_ process: Process, after delay: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            terminate(process)
        }
    }

    /// Terminates the process now, so it does not outlive Barik when called as Barik quits, and kills it if it still
    /// runs `killGracePeriod` seconds later, as a process that ignores SIGTERM would otherwise run on.
    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + killGracePeriod) {
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }
}
