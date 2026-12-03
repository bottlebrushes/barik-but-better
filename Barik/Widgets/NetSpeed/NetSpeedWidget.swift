import SwiftUI

/// Upload and download throughput of one network interface.
struct NetSpeedWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    /// `"auto"` follows the primary interface; otherwise a BSD name like `"en0"`.
    var interfaceSelection: String { config["interface"]?.stringValue ?? "auto" }
    var isInline: Bool { config["layout"]?.stringValue == "inline" }
    var interval: TimeInterval { SystemMonitorConfig.updateInterval(config) }

    @ObservedObject private var network = SystemMonitor.shared.network
    @StateObject private var demand = SystemMonitorDemand([.network])
    @State private var rect: CGRect = .zero

    var body: some View {
        Group {
            if isInline {
                HStack(spacing: 8) {
                    rateLabel("arrow.down", rate: throughput?.down)
                    rateLabel("arrow.up", rate: throughput?.up)
                }
                .font(.system(size: 12, weight: .semibold))
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    rateLabel("arrow.up", rate: throughput?.up)
                    rateLabel("arrow.down", rate: throughput?.down)
                }
                .font(.system(size: 10, weight: .semibold))
            }
        }
        .foregroundStyle(.foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        rect = geometry.frame(in: .global)
                    }
                    .onChange(of: geometry.frame(in: .global)) { _, newState in
                        rect = newState
                    }
            }
        )
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .background(.black.opacity(0.001))
        .onTapGesture {
            MenuBarPopup.show(rect: rect, id: "netspeed") {
                NetSpeedPopup(interfaceSelection: interfaceSelection, interval: interval)
            }
        }
        .systemMonitorWidgetDemand(demand, interval: interval)
    }

    private var throughput: InterfaceThroughput? {
        network.latest?.throughput(for: interfaceSelection)
    }

    private func rateLabel(_ symbol: String, rate: Double?) -> some View {
        HStack(spacing: 2) {
            ZStack(alignment: .trailing) {
                Text("888 KB/s").hidden()
                Text(rate.map(SystemMonitorFormat.rate) ?? "–")
            }
            .monospacedDigit()
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
        }
    }
}

struct NetSpeedWidget_Previews: PreviewProvider {
    static var previews: some View {
        NetSpeedWidget()
            .frame(width: 200, height: 100)
            .background(Color.black)
            .environmentObject(ConfigProvider(config: [:]))
    }
}
