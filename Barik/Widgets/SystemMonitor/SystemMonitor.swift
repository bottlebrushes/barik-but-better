import Combine
import Foundation

enum SystemMetric: Hashable {
    case cpu
    case memory
    case network
    case processes
}

/// Rolling window of samples for one metric, oldest first.
final class MetricFeed<Sample>: ObservableObject {
    @Published fileprivate(set) var history: [Sample] = []
    let capacity: Int

    var latest: Sample? { history.last }

    init(capacity: Int) {
        self.capacity = capacity
    }

    fileprivate func push(_ sample: Sample) {
        var updated = history
        updated.append(sample)
        if updated.count > capacity {
            updated.removeFirst(updated.count - capacity)
        }
        history = updated
    }

    fileprivate func clear() {
        if !history.isEmpty {
            history = []
        }
    }
}

/// Shared sampler behind the CPU, RAM and network speed widgets.
///
/// Each metric is sampled only while some view has an active
/// `SystemMonitorDemand` for it, and nothing is sampled while `SamplingGate`
/// is closed. All demands share one timer running at the shortest requested
/// interval. Main thread only.
final class SystemMonitor {
    static let shared = SystemMonitor()

    static let historyCapacity = 60
    static let processLimit = 5

    let cpu = MetricFeed<CPUSample>(capacity: historyCapacity)
    let memory = MetricFeed<MemorySample>(capacity: historyCapacity)
    let network = MetricFeed<NetworkSample>(capacity: historyCapacity)
    let processes = MetricFeed<ProcessSnapshot>(capacity: 1)

    private struct Demand {
        let metrics: Set<SystemMetric>
        /// Sampling interval while the demand is active; nil while inactive.
        var interval: TimeInterval?
    }

    private var demands: [UUID: Demand] = [:]
    private var sampledMetrics: Set<SystemMetric> = []
    private var gateIsOpen = true
    private var timer: Timer?
    private var timerInterval: TimeInterval?
    private var gateSubscription: AnyCancellable?

    private var cpuSampler = CPUSampler()
    private var networkSampler = NetworkSampler()
    private var processSampleInFlight = false
    private let processQueue = DispatchQueue(label: "Barik.SystemMonitor.processes", qos: .utility)

    private init() {
        gateSubscription = SamplingGate.shared.$isOpen
            .removeDuplicates()
            .sink { [weak self] isOpen in
                guard let self else { return }
                self.gateIsOpen = isOpen
                self.reschedule()
            }
    }

    fileprivate func register(_ metrics: Set<SystemMetric>) -> UUID {
        let token = UUID()
        demands[token] = Demand(metrics: metrics, interval: nil)
        return token
    }

    fileprivate func update(_ token: UUID, interval: TimeInterval?) {
        guard var demand = demands[token] else { return }
        let interval = interval.map { max($0, 0.5) }
        guard demand.interval != interval else { return }
        demand.interval = interval
        demands[token] = demand
        reschedule()
    }

    fileprivate func unregister(_ token: UUID) {
        guard demands.removeValue(forKey: token) != nil else { return }
        reschedule()
    }

    private func reschedule() {
        let active = demands.values.compactMap(\.interval)
        let demanded = demands.values.filter { $0.interval != nil }
            .reduce(into: Set<SystemMetric>()) { $0.formUnion($1.metrics) }
        let wanted = gateIsOpen ? demanded : []

        for metric in sampledMetrics.subtracting(wanted) {
            stopSampling(metric, keepHistory: demanded.contains(metric))
        }
        for metric in wanted.subtracting(sampledMetrics) {
            startSampling(metric)
        }
        sampledMetrics = wanted

        let interval = wanted.isEmpty ? nil : active.min()
        guard interval != timerInterval else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = interval
        guard let interval else { return }

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer.tolerance = interval * 0.1
        // First sample comes quickly so freshly shown widgets fill in.
        timer.fireDate = Date().addingTimeInterval(min(interval, 1))
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func startSampling(_ metric: SystemMetric) {
        switch metric {
        case .cpu:
            cpuSampler.prime()
        case .network:
            networkSampler.prime()
        case .memory:
            if let sample = MemorySampler.sample() {
                memory.push(sample)
            }
        case .processes:
            sampleProcesses()
        }
    }

    /// While the gate is closed the history is kept, but counters are dropped
    /// so the next delta does not span the pause.
    private func stopSampling(_ metric: SystemMetric, keepHistory: Bool) {
        switch metric {
        case .cpu:
            cpuSampler.reset()
            if !keepHistory { cpu.clear() }
        case .network:
            networkSampler.reset()
            if !keepHistory { network.clear() }
        case .memory:
            if !keepHistory { memory.clear() }
        case .processes:
            if !keepHistory { processes.clear() }
        }
    }

    private func tick() {
        if sampledMetrics.contains(.cpu), let sample = cpuSampler.sample() {
            cpu.push(sample)
        }
        if sampledMetrics.contains(.memory), let sample = MemorySampler.sample() {
            memory.push(sample)
        }
        if sampledMetrics.contains(.network), let sample = networkSampler.sample() {
            network.push(sample)
        }
        if sampledMetrics.contains(.processes) {
            sampleProcesses()
        }
    }

    private func sampleProcesses() {
        guard !processSampleInFlight else { return }
        processSampleInFlight = true
        processQueue.async { [weak self] in
            let snapshot = ProcessSampler.sample(limit: Self.processLimit)
            DispatchQueue.main.async {
                guard let self else { return }
                self.processSampleInFlight = false
                if let snapshot, self.sampledMetrics.contains(.processes) {
                    self.processes.push(snapshot)
                }
            }
        }
    }
}

/// A view's claim on `SystemMonitor` metrics. Hold it in `@StateObject`;
/// the claim is dropped when the view goes away.
final class SystemMonitorDemand: ObservableObject {
    private let token: UUID

    init(_ metrics: Set<SystemMetric>) {
        token = SystemMonitor.shared.register(metrics)
    }

    func activate(interval: TimeInterval) {
        SystemMonitor.shared.update(token, interval: interval)
    }

    func deactivate() {
        SystemMonitor.shared.update(token, interval: nil)
    }

    deinit {
        let token = token
        if Thread.isMainThread {
            SystemMonitor.shared.unregister(token)
        } else {
            DispatchQueue.main.async { SystemMonitor.shared.unregister(token) }
        }
    }
}
