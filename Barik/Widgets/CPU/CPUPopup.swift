import SwiftUI

struct CPUPopup: View {
    let interval: TimeInterval

    @ObservedObject private var cpu = SystemMonitor.shared.cpu
    @ObservedObject private var processes = SystemMonitor.shared.processes
    @StateObject private var demand = SystemMonitorDemand([.cpu, .processes])

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("CPU")
                    .foregroundStyle(.white)
                Spacer()
                Text(cpu.latest.map { SystemMonitorFormat.percent($0.usage) } ?? "–")
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))

            SparklineView(
                series: [
                    .init(values: cpu.history.map(\.usage), color: .blue),
                    .init(values: cpu.history.map(\.system), color: .red),
                ],
                maxValue: 1
            )
            .frame(height: 50)

            if let sample = cpu.latest {
                VStack(spacing: 4) {
                    SystemMonitorStatRow(
                        label: "User", value: SystemMonitorFormat.percent(sample.user), color: .blue)
                    SystemMonitorStatRow(
                        label: "System", value: SystemMonitorFormat.percent(sample.system),
                        color: .red)
                    SystemMonitorStatRow(
                        label: "Idle", value: SystemMonitorFormat.percent(1 - sample.usage))
                    if sample.loadAverage.count == 3 {
                        SystemMonitorStatRow(
                            label: "Load Average",
                            value: sample.loadAverage
                                .map { String(format: "%.2f", $0) }
                                .joined(separator: "  "))
                    }
                }

                coresView(sample.cores)
            }

            SystemMonitorDivider()

            SystemMonitorProcessList(processes: processes.latest?.topCPU) { process in
                String(format: "%.1f%%", process.cpu)
            }
        }
        .frame(width: 240)
        .padding(24)
        .systemMonitorPopupDemand(demand, interval: interval)
    }

    private func coresView(_ cores: [Double]) -> some View {
        VStack(spacing: 6) {
            SystemMonitorSectionTitle("Cores")
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(cores.indices, id: \.self) { index in
                    ZStack(alignment: .bottom) {
                        Capsule()
                            .fill(Color.white.opacity(0.1))
                        Capsule()
                            .fill(Color.blue)
                            .frame(height: max(28 * cores[index], 2))
                    }
                    .frame(height: 28)
                    .animation(.smooth, value: cores[index])
                }
            }
        }
    }
}
