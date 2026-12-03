import Combine
import Foundation

enum ScriptWidgetState: Equatable {
    /// The command has not printed anything yet.
    case waiting
    case items([ScriptItem])
    case failed(ScriptFailure)
}

/// What one `script.<name>` widget shows, and the command behind it.
final class ScriptWidgetModel: ObservableObject {
    let name: String
    @Published private(set) var state: ScriptWidgetState = .waiting
    private(set) var settings: ScriptWidgetSettings?

    private var stream: ScriptStream?
    private var timer: Timer?
    private var isRunning = false
    /// Reason for the run requested while one was in flight.
    private var pendingReason: String?
    /// Bumped on every settings change so output from an old command is dropped.
    private var generation = 0

    init(name: String) {
        self.name = name
    }

    /// Restarts the command when its settings changed.
    func apply(_ settings: ScriptWidgetSettings?) {
        guard settings != self.settings else { return }
        stop()
        generation += 1
        self.settings = settings
        guard let settings else {
            update(.waiting)
            return
        }

        switch settings.mode {
        case .stream:
            let generation = generation
            let stream = ScriptStream(
                settings: settings,
                onLine: { [weak self] line in
                    let state = Self.state(parsing: line)
                    DispatchQueue.main.async {
                        guard let self, self.generation == generation else { return }
                        self.update(state)
                    }
                },
                onExit: { [weak self, name] failure in
                    guard let failure else { return }
                    print("[script.\(name)] \(failure.message)")
                    DispatchQueue.main.async {
                        guard let self, self.generation == generation else { return }
                        self.update(.failed(failure))
                    }
                })
            self.stream = stream
            stream.start()
        case .interval:
            run(reason: "start")
            if settings.interval > 0 {
                let timer = Timer(timeInterval: settings.interval, repeats: true) { [weak self] _ in
                    self?.run(reason: "interval")
                }
                timer.tolerance = min(settings.interval * 0.1, 5)
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }
    }

    /// Runs the command again: a new run for interval widgets, a restart
    /// for stream widgets. `reason` reaches the command as `BARIK_EVENT`.
    func refresh(reason: String) {
        guard let settings else { return }
        switch settings.mode {
        case .interval: run(reason: reason)
        case .stream: stream?.restart(reason: reason)
        }
    }

    func handle(event: String) {
        guard let settings, settings.events.contains(event) else { return }
        refresh(reason: event)
    }

    /// Click actions run detached; interval widgets refresh once they exit.
    func perform(_ command: String) {
        guard let settings else { return }
        ScriptProcess.runDetached(command, environment: settings.environment(reason: "click")) {
            [weak self] in
            guard let self, self.settings?.mode == .interval else { return }
            self.run(reason: "click")
        }
    }

    /// Shows `failure` without running anything, for a widget that cannot run.
    func fail(_ failure: ScriptFailure) {
        update(.failed(failure))
    }

    private func stop() {
        stream?.stop()
        stream = nil
        timer?.invalidate()
        timer = nil
        pendingReason = nil
    }

    /// One run at a time; requests during a run queue exactly one more.
    private func run(reason: String) {
        guard let settings, settings.mode == .interval else { return }
        guard !isRunning else {
            pendingReason = reason
            return
        }
        isRunning = true
        let generation = generation
        DispatchQueue.global(qos: .utility).async { [weak self, name] in
            let state: ScriptWidgetState
            switch ScriptProcess.run(
                settings.command, environment: settings.environment(reason: reason),
                timeout: settings.timeout)
            {
            case .success(let output):
                state = Self.state(parsing: output)
            case .failure(let failure):
                print("[script.\(name)] \(failure.message)")
                state = .failed(failure)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRunning = false
                guard self.generation == generation else {
                    // A run for the new settings may have queued behind this one.
                    self.runPending()
                    return
                }
                self.update(state)
                self.runPending()
            }
        }
    }

    private func runPending() {
        guard let reason = pendingReason else { return }
        pendingReason = nil
        run(reason: reason)
    }

    private func update(_ state: ScriptWidgetState) {
        if state != self.state { self.state = state }
    }

    private static func state(parsing output: Data) -> ScriptWidgetState {
        do {
            return .items(try ScriptOutput.parse(output))
        } catch let failure as ScriptFailure {
            return .failed(failure)
        } catch {
            return .failed(ScriptFailure(message: "Could not read the output", detail: "\(error)"))
        }
    }
}

/// Owns every script widget's command, however many bars draw it.
final class ScriptWidgetManager {
    static let shared = ScriptWidgetManager()
    static let idPrefix = "script."

    private var models: [String: ScriptWidgetModel] = [:]
    private var configSubscription: AnyCancellable?

    private init() {}

    func model(named name: String) -> ScriptWidgetModel {
        if let model = models[name] { return model }
        let model = ScriptWidgetModel(name: name)
        models[name] = model
        return model
    }

    /// Follows the config: starts, restarts and stops commands as
    /// `script.<name>` entries and their tables change.
    func start() {
        configSubscription = ConfigManager.shared.$config
            .receive(on: DispatchQueue.main)
            .sink { [weak self] config in self?.apply(config) }
    }

    /// `barik trigger <event>`: refreshes the widgets listing the event.
    func trigger(_ event: String) {
        models.values.forEach { $0.handle(event: event) }
    }

    private func apply(_ config: Config) {
        var wanted: [String: ScriptWidgetSettings] = [:]
        var misconfigured = Set<String>()
        for item in config.rootToml.widgets.displayed where item.id.hasPrefix(Self.idPrefix) {
            let name = String(item.id.dropFirst(Self.idPrefix.count))
            guard wanted[name] == nil, !misconfigured.contains(name) else { continue }
            let widgetConfig = (config.rootToml.widgets.config(for: item.id) ?? [:])
                .merging(item.inlineParams) { _, inline in inline }
            guard
                let settings = ScriptWidgetSettings(
                    name: name, config: widgetConfig, root: config.rootToml.script)
            else {
                misconfigured.insert(name)
                continue
            }
            wanted[name] = settings
        }
        for (name, model) in models where wanted[name] == nil {
            model.apply(nil)
        }
        for name in misconfigured {
            model(named: name).fail(
                ScriptFailure(
                    message: "No command",
                    detail: "Set `command` in [widgets.\(Self.idPrefix)\(name)]."))
        }
        for (name, settings) in wanted {
            model(named: name).apply(settings)
        }
    }
}
