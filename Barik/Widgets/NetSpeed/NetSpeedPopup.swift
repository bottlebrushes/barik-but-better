import SwiftUI

struct NetSpeedPopup: View {
    let interfaceSelection: String
    let interval: TimeInterval

    @ObservedObject private var network = SystemMonitor.shared.network
    @StateObject private var demand = SystemMonitorDemand([.network])

    private var interfaceName: String? {
        network.latest?.interfaceName(for: interfaceSelection)
    }

    private var history: [InterfaceThroughput?] {
        network.history.map { $0.throughput(for: interfaceSelection) }
    }

    var body: some View {
        let throughput = network.latest?.throughput(for: interfaceSelection)
        let downHistory = history.map { $0?.down ?? 0 }
        let upHistory = history.map { $0?.up ?? 0 }
        let peak = max(downHistory.max() ?? 0, upHistory.max() ?? 0)

        VStack(spacing: 12) {
            HStack {
                Text("Network")
                    .foregroundStyle(.white)
                Spacer()
                Text(interfaceName ?? "Offline")
                    .foregroundStyle(.gray)
            }
            .font(.system(size: 13, weight: .semibold))

            SparklineView(
                series: [
                    .init(values: downHistory, color: .blue),
                    .init(values: upHistory, color: .red),
                ],
                // Keep a quiet link from drawing noise as full-height spikes.
                maxValue: max(peak, 10_000)
            )
            .frame(height: 50)

            VStack(spacing: 4) {
                SystemMonitorStatRow(
                    label: "Download",
                    value: throughput.map { SystemMonitorFormat.rate($0.down) } ?? "–",
                    color: .blue)
                SystemMonitorStatRow(
                    label: "Upload",
                    value: throughput.map { SystemMonitorFormat.rate($0.up) } ?? "–",
                    color: .red)
                SystemMonitorStatRow(
                    label: "Peak", value: SystemMonitorFormat.rate(peak))
            }

            let others = otherInterfaces
            if !others.isEmpty {
                SystemMonitorDivider()

                VStack(spacing: 4) {
                    SystemMonitorSectionTitle("Other Interfaces")
                    ForEach(others) { item in
                        SystemMonitorStatRow(
                            label: item.name,
                            value:
                                "↓ \(SystemMonitorFormat.rate(item.down))  ↑ \(SystemMonitorFormat.rate(item.up))"
                        )
                    }
                }
            }
        }
        .frame(width: 240)
        .padding(24)
        .systemMonitorPopupDemand(demand, interval: interval)
    }

    /// Interfaces other than the shown one that are moving traffic.
    private var otherInterfaces: [InterfaceThroughput] {
        guard let latest = network.latest else { return [] }
        return latest.interfaces.filter { item in
            item.name != interfaceName && (item.down > 0 || item.up > 0)
        }
    }
}
