import AppKit
import Combine
import Foundation

// MARK: - Playback State

/// Represents the current playback state.
enum PlaybackState: String {
    case playing, paused, stopped
}

// MARK: - Now Playing Song Model

/// A model representing the currently playing song.
struct NowPlayingSong: Equatable, Identifiable {
    var id: String { title + artist }
    /// The app playing the song.
    let bundleIdentifier: String?
    let state: PlaybackState
    let title: String
    let artist: String
    let albumArtURL: URL?
    let duration: Double?  // Duration in seconds
    /// The elapsed time in seconds at `elapsedTimeMeasuredAt`. The model holds this measurement rather than the
    /// position, so it does not change while the song plays and the bar is not re-rendered for the position.
    let elapsedTime: Double?
    let elapsedTimeMeasuredAt: Date
    let playbackRate: Double
    /// Whether the player accepts seeking to a position.
    let canSeek: Bool

    init(
        bundleIdentifier: String?, state: PlaybackState, title: String, artist: String,
        albumArtURL: URL?, duration: Double?, elapsedTime: Double?, elapsedTimeMeasuredAt: Date,
        playbackRate: Double, canSeek: Bool
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.state = state
        self.title = title
        self.artist = artist
        self.albumArtURL = albumArtURL
        self.duration = duration
        self.elapsedTime = elapsedTime
        self.elapsedTimeMeasuredAt = elapsedTimeMeasuredAt
        self.playbackRate = playbackRate
        self.canSeek = canSeek
    }

    /// Initializes a song model from a given output string.
    /// - Parameters:
    ///   - application: The name of the music application.
    ///   - output: The output string returned by AppleScript.
    init?(application: MusicApp, from output: String) {
        let components = output.components(separatedBy: "|")
        guard components.count == 6,
            let state = PlaybackState(rawValue: components[0])
        else {
            return nil
        }
        // Replace commas with dots for correct decimal conversion.
        let positionString = components[4].replacingOccurrences(
            of: ",", with: ".")
        let durationString = components[5].replacingOccurrences(
            of: ",", with: ".")
        guard let position = Double(positionString),
            let duration = Double(durationString)
        else {
            return nil
        }

        self.init(
            bundleIdentifier: application.bundleIdentifier,
            state: state,
            title: components[1],
            artist: components[2],
            albumArtURL: URL(string: components[3]),
            duration: application == .spotify ? duration / 1000 : duration,
            elapsedTime: position,
            elapsedTimeMeasuredAt: Date(),
            playbackRate: 1,
            canSeek: true
        )
    }

    /// The position in seconds at `date`, estimated from the elapsed time while playing.
    func position(at date: Date = Date()) -> Double? {
        guard var position = elapsedTime else { return nil }
        if state == .playing {
            position += date.timeIntervalSince(elapsedTimeMeasuredAt) * playbackRate
        }
        if let duration, duration > 0 {
            position = min(max(position, 0), duration)
        }
        return position
    }

    /// The same song measured at `position` now, shown while the player applies a seek.
    func seeked(to position: Double) -> NowPlayingSong {
        NowPlayingSong(
            bundleIdentifier: bundleIdentifier, state: state, title: title, artist: artist,
            albumArtURL: albumArtURL, duration: duration, elapsedTime: position,
            elapsedTimeMeasuredAt: Date(), playbackRate: playbackRate, canSeek: canSeek)
    }

    /// Whether this song shows the same as `other`: everything matches, and the positions they estimate now are
    /// within a second, so a new measurement of a song that keeps playing is not published again.
    func isEquivalent(to other: NowPlayingSong) -> Bool {
        guard bundleIdentifier == other.bundleIdentifier, state == other.state,
            title == other.title, artist == other.artist, albumArtURL == other.albumArtURL,
            duration == other.duration, playbackRate == other.playbackRate,
            canSeek == other.canSeek
        else {
            return false
        }
        let now = Date()
        switch (position(at: now), other.position(at: now)) {
        case (nil, nil):
            return true
        case let (position?, otherPosition?):
            return abs(position - otherPosition) < 1
        default:
            return false
        }
    }
}

// MARK: - Supported Music Applications

/// Supported music applications with corresponding AppleScript commands.
enum MusicApp: String, CaseIterable {
    case spotify = "Spotify"
    case music = "Music"

    var bundleIdentifier: String {
        switch self {
        case .spotify:
            return "com.spotify.client"
        case .music:
            return "com.apple.Music"
        }
    }

    /// The notification name for playback state changes.
    var notificationName: Notification.Name {
        switch self {
        case .spotify:
            return Notification.Name("com.spotify.client.PlaybackStateChanged")
        case .music:
            return Notification.Name("com.apple.Music.playerInfo")
        }
    }

    /// AppleScript to fetch the now playing song.
    var nowPlayingScript: String {
        if self == .music {
            return """
                if application "Music" is running then
                    tell application "Music"
                        if player state is playing or player state is paused then
                            set currentTrack to current track
                            try
                                set artworkURL to (get URL of artwork 1 of currentTrack) as text
                            on error
                                set artworkURL to ""
                            end try
                            set stateText to ""
                            if player state is playing then
                                set stateText to "playing"
                            else if player state is paused then
                                set stateText to "paused"
                            end if
                            return stateText & "|" & (name of currentTrack) & "|" & (artist of currentTrack) & "|" & artworkURL & "|" & (player position as text) & "|" & ((duration of currentTrack) as text)
                        else
                            return "stopped"
                        end if
                    end tell
                else
                    return "stopped"
                end if
                """
        } else {
            return """
                if application "\(rawValue)" is running then
                    tell application "\(rawValue)"
                        if player state is playing then
                            set currentTrack to current track
                            return "playing|" & (name of currentTrack) & "|" & (artist of currentTrack) & "|" & (artwork url of currentTrack) & "|" & player position & "|" & (duration of currentTrack)
                        else if player state is paused then
                            set currentTrack to current track
                            return "paused|" & (name of currentTrack) & "|" & (artist of currentTrack) & "|" & (artwork url of currentTrack) & "|" & player position & "|" & (duration of currentTrack)
                        else
                            return "stopped"
                        end if
                    end tell
                else
                    return "stopped"
                end if
                """
        }
    }

    var previousTrackCommand: String {
        "tell application \"\(rawValue)\" to previous track"
    }

    var togglePlayPauseCommand: String {
        "tell application \"\(rawValue)\" to playpause"
    }

    var nextTrackCommand: String {
        "tell application \"\(rawValue)\" to next track"
    }

    /// Both apps take the player position in seconds.
    func seekCommand(to position: Double) -> String {
        "tell application \"\(rawValue)\" to set player position to \(String(format: "%.3f", position))"
    }
}

// MARK: - Now Playing Provider

/// Provides functionality to fetch the now playing song and execute playback commands through AppleScript.
final class NowPlayingProvider {

    /// Returns the current playing song from any supported music application.
    static func fetchNowPlaying() -> NowPlayingSong? {
        for app in MusicApp.allCases {
            if let song = fetchNowPlaying(from: app) {
                return song
            }
        }
        return nil
    }

    /// Returns the now playing song for a specific music application.
    static func fetchNowPlaying(from app: MusicApp) -> NowPlayingSong? {
        guard let output = runAppleScript(app.nowPlayingScript),
            output != "stopped"
        else {
            return nil
        }
        return NowPlayingSong(application: app, from: output)
    }

    /// Checks if the specified music application is currently running.
    static func isAppRunning(_ app: MusicApp) -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.localizedName == app.rawValue
        }
    }

    /// Executes the provided AppleScript and returns the trimmed result.
    @discardableResult
    static func runAppleScript(_ script: String) -> String? {
        guard let appleScript = NSAppleScript(source: script) else {
            return nil
        }
        var error: NSDictionary?
        let outputDescriptor = appleScript.executeAndReturnError(&error)
        if let error = error {
            print("AppleScript Error: \(error)")
            return nil
        }
        return outputDescriptor.stringValue?.trimmingCharacters(
            in: .whitespacesAndNewlines)
    }

    /// Returns the app playing `song`, or the first running music application.
    static func activeMusicApp(for song: NowPlayingSong?) -> MusicApp? {
        if let app = MusicApp.allCases.first(where: { $0.bundleIdentifier == song?.bundleIdentifier }) {
            return app
        }
        return MusicApp.allCases.first { isAppRunning($0) }
    }

    /// Executes a playback command for the active music application.
    static func executeCommand(for song: NowPlayingSong?, _ command: (MusicApp) -> String) {
        guard let activeApp = activeMusicApp(for: song) else { return }
        _ = runAppleScript(command(activeApp))
    }
}

// MARK: - Now Playing Manager

/// An observable manager that follows the system-wide Now Playing session through media-control when it is
/// installed, and Spotify and Music through AppleScript otherwise.
final class NowPlayingManager: ObservableObject {
    static let shared = NowPlayingManager()

    @Published private(set) var nowPlaying: NowPlayingSong?

    // MARK: Source Selection

    /// Seconds between looks for media-control while it is not installed.
    private static let installCheckInterval: TimeInterval = 30

    private var mediaControl: MediaControl?
    /// The executable whose `media-control test` is running.
    private var testingExecutablePath: String?
    /// Executables whose `media-control test` failed; they are not tried again until Barik restarts.
    private var nonFunctionalExecutablePaths: Set<String> = []
    private var installCheckCancellable: AnyCancellable?
    private var configCancellable: AnyCancellable?
    private var wakeObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    private var configuredMediaControlPath: String? {
        ConfigManager.shared.globalWidgetConfig(for: "default.nowplaying")["media-control-path"]?
            .stringValue
    }

    // MARK: AppleScript State

    private var notificationTasks: [Task<Void, Never>] = []
    private var positionUpdateCancellable: AnyCancellable?
    private var isAppleScriptActive: Bool { positionUpdateCancellable != nil }

    // MARK: media-control State

    private var payload: MediaControlPayload?
    private var artworkURL: URL?
    private var artworkTrackKey: String?
    /// The track artwork was last fetched for, and how many times.
    private var fetchTrackKey: String?
    private var fetchCount = 0
    /// Set while `get` runs, so stream updates do not start more fetches at once.
    private var isFetchingArtwork = false
    /// A track is fetched at most this many times, as some players, such as browsers, may never report an artwork.
    private static let maxArtworkFetches = 3
    /// Artwork is written to this directory so the URL-based image views can load it.
    private let artworkDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("barik-now-playing", isDirectory: true)

    private init() {
        try? FileManager.default.removeItem(at: artworkDirectory)
        try? FileManager.default.createDirectory(
            at: artworkDirectory, withIntermediateDirectories: true)

        selectSource()

        configCancellable = ConfigManager.shared.$config
            .dropFirst()
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.selectSource()
            }

        // The stream can stop reporting after sleep without exiting, so it is started again on wake.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.mediaControl?.restart()
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.mediaControl?.stop()
            try? FileManager.default.removeItem(at: self.artworkDirectory)
        }
    }

    deinit {
        notificationTasks.forEach { $0.cancel() }
        mediaControl?.stop()
    }

    /// Uses media-control when an executable that works on this macOS is found, and AppleScript otherwise.
    private func selectSource() {
        guard
            let executableURL = MediaControl.executableURL(
                configuredPath: configuredMediaControlPath),
            !nonFunctionalExecutablePaths.contains(executableURL.path)
        else {
            useAppleScript()
            return
        }
        guard executableURL != mediaControl?.executableURL,
            testingExecutablePath != executableURL.path
        else { return }

        testingExecutablePath = executableURL.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let isFunctional = MediaControl.isFunctional(at: executableURL)
            DispatchQueue.main.async {
                guard let self else { return }
                self.testingExecutablePath = nil
                if isFunctional {
                    self.useMediaControl(at: executableURL)
                } else {
                    print("media-control at \(executableURL.path) does not work on this macOS")
                    self.nonFunctionalExecutablePaths.insert(executableURL.path)
                }
                // The config may have named another executable while the test ran.
                self.selectSource()
            }
        }
    }

    private func useMediaControl(at executableURL: URL) {
        guard executableURL != mediaControl?.executableURL else { return }
        stopAppleScript()
        mediaControl?.stop()
        resetMediaControlState()
        let mediaControl = MediaControl(
            executableURL: executableURL,
            onPayload: { [weak self] payload in
                self?.update(payload)
            },
            onUnavailable: { [weak self] in
                guard let self else { return }
                // The executable was removed; fall back to another one or to AppleScript.
                self.mediaControl = nil
                self.resetMediaControlState()
                self.publish(nil)
                self.selectSource()
            }
        )
        self.mediaControl = mediaControl
        mediaControl.start()
    }

    private func useAppleScript() {
        if let mediaControl {
            mediaControl.stop()
            self.mediaControl = nil
            resetMediaControlState()
            publish(nil)
        }
        startAppleScript()
        if installCheckCancellable == nil {
            // Picks up media-control installed while Barik runs.
            installCheckCancellable = Timer.publish(
                every: Self.installCheckInterval, on: .main, in: .common
            )
            .autoconnect()
            .sink { [weak self] _ in
                self?.selectSource()
            }
        }
    }

    /// Publishes `song` unless it shows the same as the current one.
    private func publish(_ song: NowPlayingSong?) {
        switch (song, nowPlaying) {
        case (nil, nil):
            return
        case let (song?, current?) where song.isEquivalent(to: current):
            return
        default:
            nowPlaying = song
        }
    }

    // MARK: AppleScript Source

    private func startAppleScript() {
        guard !isAppleScriptActive else { return }
        setupNotificationObservers()
        // Initial fetch to populate current state
        updateNowPlaying()
        // Timer for position updates only (only when playing)
        setupPositionUpdates()
    }

    private func stopAppleScript() {
        notificationTasks.forEach { $0.cancel() }
        notificationTasks = []
        positionUpdateCancellable = nil
        installCheckCancellable = nil
    }

    /// Sets up observers for music app notifications using DistributedNotificationCenter.
    private func setupNotificationObservers() {
        for app in MusicApp.allCases {
            let task = Task { @MainActor [weak self] in
                let notifications = DistributedNotificationCenter.default().notifications(
                    named: app.notificationName
                )
                for await _ in notifications {
                    self?.handleNotification(from: app)
                }
            }
            notificationTasks.append(task)
        }
    }

    /// Handles a notification from a music application.
    @MainActor
    private func handleNotification(from app: MusicApp) {
        // Fetch on background thread to avoid blocking
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let song = NowPlayingProvider.fetchNowPlaying(from: app)
            DispatchQueue.main.async {
                self?.publishAppleScriptSong(song)
            }
        }
    }

    /// Sets up a timer that catches seeks and state changes the apps do not notify about.
    private func setupPositionUpdates() {
        positionUpdateCancellable = Timer.publish(every: 1.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self,
                    let current = self.nowPlaying,
                    current.state == .playing
                else { return }
                self.updateNowPlaying()
            }
    }

    /// Updates the now playing song asynchronously.
    private func updateNowPlaying() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let song = NowPlayingProvider.fetchNowPlaying()
            DispatchQueue.main.async {
                self?.publishAppleScriptSong(song)
            }
        }
    }

    /// Publishes a fetched song unless media-control took over while it was fetched.
    private func publishAppleScriptSong(_ song: NowPlayingSong?) {
        guard isAppleScriptActive else { return }
        publish(song)
    }

    // MARK: media-control Source

    private func update(_ payload: MediaControlPayload?) {
        self.payload = payload
        guard let payload else {
            setArtwork(nil, for: nil)
            fetchTrackKey = nil
            publishMediaControlSong()
            return
        }
        fetchArtworkIfNeeded(for: payload.trackKey)
        publishMediaControlSong()
    }

    private func publishMediaControlSong() {
        // A new track shows no artwork until its own is fetched, rather than the previous track's.
        let currentArtworkURL = artworkTrackKey == payload?.trackKey ? artworkURL : nil
        publish(payload?.song(artworkURL: currentArtworkURL))
    }

    private func resetMediaControlState() {
        payload = nil
        setArtwork(nil, for: nil)
        fetchTrackKey = nil
        fetchCount = 0
    }

    /// The artwork sometimes arrives after the title, so a track without one is fetched again on later updates, up
    /// to `maxArtworkFetches` times.
    private func fetchArtworkIfNeeded(for trackKey: String) {
        guard let executableURL = mediaControl?.executableURL else { return }
        if trackKey != fetchTrackKey {
            fetchTrackKey = trackKey
            fetchCount = 0
        }
        let hasArtwork = artworkTrackKey == trackKey && artworkURL != nil
        guard !hasArtwork, !isFetchingArtwork, fetchCount < Self.maxArtworkFetches else { return }
        isFetchingArtwork = true
        fetchCount += 1
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fetched = MediaControl.fetchArtwork(at: executableURL)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isFetchingArtwork = false
                // The artwork is kept only when `get` reported it for the track that is still current.
                if let fetched, fetched.trackKey == trackKey, self.payload?.trackKey == trackKey {
                    self.setArtwork(fetched.artwork, for: trackKey)
                    self.publishMediaControlSong()
                }
                // An update for another track during the fetch did not start one for that track.
                if let current = self.payload?.trackKey, current != trackKey {
                    self.fetchArtworkIfNeeded(for: current)
                }
            }
        }
    }

    /// Writes each artwork to a new file, because the image cache is keyed by URL; the previous file is removed.
    private func setArtwork(_ artwork: (data: Data, fileExtension: String)?, for trackKey: String?) {
        if let artworkURL {
            try? FileManager.default.removeItem(at: artworkURL)
        }
        artworkURL = nil
        artworkTrackKey = trackKey
        guard let artwork else { return }
        let url = artworkDirectory.appendingPathComponent(
            "\(UUID().uuidString).\(artwork.fileExtension)")
        if (try? artwork.data.write(to: url)) != nil {
            artworkURL = url
        }
    }

    // MARK: Playback Controls

    /// Skips to the previous track.
    func previousTrack() {
        if let executableURL = mediaControl?.executableURL {
            MediaControl.send(at: executableURL, ["previous-track"])
        } else {
            NowPlayingProvider.executeCommand(for: nowPlaying) { $0.previousTrackCommand }
        }
    }

    /// Toggles between play and pause.
    func togglePlayPause() {
        if let executableURL = mediaControl?.executableURL {
            MediaControl.send(at: executableURL, ["toggle-play-pause"])
        } else {
            NowPlayingProvider.executeCommand(for: nowPlaying) { $0.togglePlayPauseCommand }
        }
    }

    /// Skips to the next track.
    func nextTrack() {
        if let executableURL = mediaControl?.executableURL {
            MediaControl.send(at: executableURL, ["next-track"])
        } else {
            NowPlayingProvider.executeCommand(for: nowPlaying) { $0.nextTrackCommand }
        }
    }

    /// Seeks the current song to `position` seconds.
    func seek(to position: Double) {
        guard let song = nowPlaying, song.canSeek else { return }
        let position = max(0, song.duration.map { min(position, $0) } ?? position)
        if let executableURL = mediaControl?.executableURL {
            MediaControl.send(at: executableURL, ["seek", String(format: "%.3f", position)])
        } else {
            NowPlayingProvider.executeCommand(for: song) { $0.seekCommand(to: position) }
        }
        // Shows the new position before the player reports it.
        nowPlaying = song.seeked(to: position)
    }

    /// Opens and activates the application that is currently playing.
    func openMusicApp() {
        guard let bundleIdentifier = nowPlaying?.bundleIdentifier,
            let bundleURL = NSRunningApplication.runningApplications(
                withBundleIdentifier: bundleIdentifier
            ).first?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
        else { return }
        NSWorkspace.shared.open(bundleURL)
    }
}
