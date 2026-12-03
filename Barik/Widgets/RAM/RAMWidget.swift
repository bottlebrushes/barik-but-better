import SwiftUI

/// Compact memory usage readout, colored by memory pressure.
struct RAMWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    var showIcon: Bool { config["show-icon"]?.boolValue ?? true }
    var showsUsed: Bool { config["display"]?.stringValue == "used" }
    var interval: TimeInterval { SystemMonitorConfig.updateInterval(config) }

    @ObservedObject private var memory = SystemMonitor.shared.memory
    @StateObject private var demand = SystemMonitorDemand([.memory])
    @State private var rect: CGRect = .zero

    var body: some View {
        HStack(spacing: 4) {
            if showIcon {
                Image(systemName: "memorychip")
            }
            ZStack(alignment: .trailing) {
                Text(showsUsed ? "88.8 GB" : "100%").hidden()
                Text(valueText)
                    .foregroundStyle(pressureColor)
            }
            .monospacedDigit()
        }
        .font(.system(size: 13, weight: .semibold))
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
            MenuBarPopup.show(rect: rect, id: "ram") {
                RAMPopup(interval: interval)
            }
        }
        .systemMonitorWidgetDemand(demand, interval: interval)
    }

    private var valueText: String {
        guard let sample = memory.latest else { return "–" }
        if showsUsed {
            return String(format: "%.1f GB", Double(sample.used) / 1_073_741_824)
        }
        return SystemMonitorFormat.percent(sample.usedFraction)
    }

    private var pressureColor: Color {
        switch memory.latest?.pressure {
        case .critical: return .red
        case .warning: return .yellow
        default: return .foregroundOutside
        }
    }
}

struct RAMWidget_Previews: PreviewProvider {
    static var previews: some View {
        RAMWidget()
            .frame(width: 200, height: 100)
            .background(Color.black)
            .environmentObject(ConfigProvider(config: [:]))
    }
}
