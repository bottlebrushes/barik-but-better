import SwiftUI

// MARK: - Config

enum SystemMonitorConfig {
    static let defaultInterval: TimeInterval = 2

    /// `update-interval` in seconds; accepts integers and floats.
    static func updateInterval(_ config: ConfigData) -> TimeInterval {
        switch config["update-interval"] {
        case .int(let value):
            return TimeInterval(value)
        case .double(let value):
            return value
        default:
            return defaultInterval
        }
    }
}

// MARK: - Formatting

enum SystemMonitorFormat {
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    static func bytes(_ value: UInt64) -> String {
        byteFormatter.string(fromByteCount: Int64(clamping: value))
    }

    /// Decimal units like Activity Monitor's network tab: "840 B/s", "1.2 MB/s", "34 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1000 else {
            return "\(Int(bytesPerSecond.rounded())) B/s"
        }
        var value = bytesPerSecond / 1000
        var unit = "KB"
        for next in ["MB", "GB"] where value >= 1000 {
            value /= 1000
            unit = next
        }
        return value < 10
            ? String(format: "%.1f %@/s", value, unit)
            : "\(Int(value.rounded())) \(unit)/s"
    }
}

// MARK: - Demand

extension View {
    /// Keeps `demand` active while this bar widget is shown and reports the
    /// bar window to `SamplingGate`.
    func systemMonitorWidgetDemand(
        _ demand: SystemMonitorDemand, interval: TimeInterval
    ) -> some View {
        background(SamplingGateWindowReader().frame(width: 0, height: 0))
            .onAppear { demand.activate(interval: interval) }
            .onDisappear { demand.deactivate() }
            .onChange(of: interval) { _, newInterval in
                demand.activate(interval: newInterval)
            }
    }

    /// Keeps `demand` active while this popup is shown. A closed popup stays
    /// in its hidden panel until the next popup replaces it, so the demand is
    /// dropped as soon as the popup starts hiding.
    func systemMonitorPopupDemand(
        _ demand: SystemMonitorDemand, interval: TimeInterval
    ) -> some View {
        onAppear { demand.activate(interval: interval) }
            .onDisappear { demand.deactivate() }
            .onReceive(NotificationCenter.default.publisher(for: .willHideWindow)) { _ in
                demand.deactivate()
            }
    }
}

// MARK: - Shared popup views

/// Line chart of recent values, right-aligned so the newest sample sits at the trailing edge.
struct SparklineView: View {
    struct Series {
        let values: [Double]
        let color: Color
    }

    let series: [Series]
    let maxValue: Double
    var capacity: Int = SystemMonitor.historyCapacity

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(series.indices, id: \.self) { index in
                    let line = series[index]
                    area(for: line.values, in: geometry.size)
                        .fill(
                            LinearGradient(
                                colors: [line.color.opacity(0.35), line.color.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom))
                    path(for: line.values, in: geometry.size)
                        .stroke(line.color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func points(for values: [Double], in size: CGSize) -> [CGPoint] {
        guard capacity > 1, maxValue > 0 else { return [] }
        let step = size.width / CGFloat(capacity - 1)
        let offset = capacity - values.count
        return values.enumerated().map { index, value in
            CGPoint(
                x: CGFloat(offset + index) * step,
                y: size.height * (1 - CGFloat(min(max(value / maxValue, 0), 1))))
        }
    }

    private func path(for values: [Double], in size: CGSize) -> Path {
        Path { path in
            let points = points(for: values, in: size)
            guard let first = points.first else { return }
            path.move(to: first)
            points.dropFirst().forEach { path.addLine(to: $0) }
        }
    }

    private func area(for values: [Double], in size: CGSize) -> Path {
        Path { path in
            let points = points(for: values, in: size)
            guard let first = points.first, let last = points.last else { return }
            path.move(to: CGPoint(x: first.x, y: size.height))
            points.forEach { path.addLine(to: $0) }
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.closeSubpath()
        }
    }
}

/// Label on the left, value on the right, in the popups' gray/white style.
struct SystemMonitorStatRow: View {
    let label: String
    let value: String
    var color: Color = .white

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.gray)
            Spacer()
            Text(value)
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .font(.system(size: 12))
    }
}

/// Section header used inside the system monitor popups.
struct SystemMonitorSectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.gray)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Top processes list; `value` formats the column shown on the right.
struct SystemMonitorProcessList: View {
    let processes: [ProcessUsage]?
    let value: (ProcessUsage) -> String

    var body: some View {
        VStack(spacing: 6) {
            SystemMonitorSectionTitle("Top Processes")
            if let processes {
                ForEach(processes) { process in
                    HStack(spacing: 8) {
                        Text(process.name)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(value(process))
                            .foregroundStyle(.gray)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12))
                }
            } else {
                ProgressView()
                    .scaleEffect(0.5)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Divider matching the other popups.
struct SystemMonitorDivider: View {
    var body: some View {
        Divider()
            .background(Color.gray.opacity(0.3))
    }
}
