import SwiftUI

/// Compact CPU usage readout.
struct CPUWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    var showIcon: Bool { config["show-icon"]?.boolValue ?? true }
    var warningLevel: Int { config["warning-level"]?.intValue ?? 70 }
    var criticalLevel: Int { config["critical-level"]?.intValue ?? 90 }
    var interval: TimeInterval { SystemMonitorConfig.updateInterval(config) }

    @ObservedObject private var cpu = SystemMonitor.shared.cpu
    @StateObject private var demand = SystemMonitorDemand([.cpu])
    @State private var rect: CGRect = .zero

    var body: some View {
        HStack(spacing: 4) {
            if showIcon {
                Image(systemName: "cpu")
            }
            ZStack(alignment: .trailing) {
                Text("100%").hidden()
                Text(cpu.latest.map { SystemMonitorFormat.percent($0.usage) } ?? "–")
                    .foregroundStyle(usageColor)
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
            MenuBarPopup.show(rect: rect, id: "cpu") {
                CPUPopup(interval: interval)
            }
        }
        .systemMonitorWidgetDemand(demand, interval: interval)
    }

    private var usageColor: Color {
        let percent = Int(((cpu.latest?.usage ?? 0) * 100).rounded())
        if percent >= criticalLevel {
            return .red
        } else if percent >= warningLevel {
            return .yellow
        }
        return .foregroundOutside
    }
}

struct CPUWidget_Previews: PreviewProvider {
    static var previews: some View {
        CPUWidget()
            .frame(width: 200, height: 100)
            .background(Color.black)
            .environmentObject(ConfigProvider(config: [:]))
    }
}
