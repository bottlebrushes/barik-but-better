import SwiftUI

/// Toggles idle-sleep prevention. Click toggles (or opens the popup with
/// `click-action = "popup"`); Option-click does the other one.
struct CaffeinateWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    var opensPopupOnClick: Bool { config["click-action"]?.stringValue == "popup" }
    var keepDisplayAwake: Bool { config["keep-display-awake"]?.boolValue ?? false }
    var showRemaining: Bool { config["show-remaining"]?.boolValue ?? true }
    /// Timer choices offered in the popup, in minutes.
    var durations: [Int] {
        guard let values = config["durations"]?.arrayValue else { return [15, 30, 60, 120] }
        var seen = Set<Int>()
        return values.compactMap(\.intValue).filter { $0 > 0 && seen.insert($0).inserted }
    }

    @ObservedObject private var manager = CaffeinateManager.shared
    @State private var rect: CGRect = .zero

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: manager.isActive ? "cup.and.heat.waves.fill" : "cup.and.saucer")
                .contentTransition(.symbolEffect(.replace))
                .opacity(manager.isActive ? 1 : 0.6)

            if showRemaining, let endDate = manager.endDate {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(CaffeinateFormat.remaining(until: endDate, now: context.date))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                }
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(.foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .animation(.easeInOut(duration: 0.15), value: manager.isActive)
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
            if opensPopupOnClick != NSEvent.modifierFlags.contains(.option) {
                MenuBarPopup.show(rect: rect, id: "caffeinate") {
                    CaffeinatePopup(durations: durations, keepDisplayAwake: keepDisplayAwake)
                }
            } else {
                manager.toggle(keepDisplayAwake: keepDisplayAwake)
            }
        }
    }
}

enum CaffeinateFormat {
    /// "45m", "1h 5m", "2h".
    static func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// Time left, rounded up to the minute.
    static func remaining(until endDate: Date, now: Date) -> String {
        let minutes = max(Int((endDate.timeIntervalSince(now) / 60).rounded(.up)), 1)
        return duration(minutes: minutes)
    }
}

struct CaffeinateWidget_Previews: PreviewProvider {
    static var previews: some View {
        CaffeinateWidget()
            .frame(width: 200, height: 100)
            .background(Color.black)
            .environmentObject(ConfigProvider(config: [:]))
    }
}
