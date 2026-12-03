import SwiftUI

struct RAMPopup: View {
    let interval: TimeInterval

    @ObservedObject private var memory = SystemMonitor.shared.memory
    @ObservedObject private var processes = SystemMonitor.shared.processes
    @StateObject private var demand = SystemMonitorDemand([.memory, .processes])

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Memory")
                    .foregroundStyle(.white)
                Spacer()
                Text(memory.latest.map { SystemMonitorFormat.percent($0.usedFraction) } ?? "–")
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))

            SparklineView(
                series: [
                    .init(
                        values: memory.history.map(\.usedFraction),
                        color: pressureColor(memory.latest?.pressure))
                ],
                maxValue: 1
            )
            .frame(height: 50)

            if let sample = memory.latest {
                VStack(spacing: 4) {
                    SystemMonitorStatRow(
                        label: "Used",
                        value:
                            "\(SystemMonitorFormat.bytes(sample.used)) of \(SystemMonitorFormat.bytes(sample.total))"
                    )
                    SystemMonitorStatRow(
                        label: "Pressure",
                        value: pressureLabel(sample.pressure),
                        color: pressureColor(sample.pressure))
                }

                VStack(spacing: 4) {
                    SystemMonitorStatRow(
                        label: "App Memory", value: SystemMonitorFormat.bytes(sample.app))
                    SystemMonitorStatRow(
                        label: "Wired", value: SystemMonitorFormat.bytes(sample.wired))
                    SystemMonitorStatRow(
                        label: "Compressed", value: SystemMonitorFormat.bytes(sample.compressed))
                    SystemMonitorStatRow(
                        label: "Cached Files", value: SystemMonitorFormat.bytes(sample.cached))
                    SystemMonitorStatRow(
                        label: "Swap Used", value: SystemMonitorFormat.bytes(sample.swapUsed))
                }
            }

            SystemMonitorDivider()

            SystemMonitorProcessList(processes: processes.latest?.topMemory) { process in
                SystemMonitorFormat.bytes(process.memory)
            }
        }
        .frame(width: 240)
        .padding(24)
        .systemMonitorPopupDemand(demand, interval: interval)
    }

    private func pressureLabel(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }

    private func pressureColor(_ pressure: MemoryPressure?) -> Color {
        switch pressure {
        case .critical: return .red
        case .warning: return .yellow
        default: return .green
        }
    }
}
