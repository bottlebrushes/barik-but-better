import SwiftUI

struct CaffeinatePopup: View {
    let durations: [Int]
    let keepDisplayAwake: Bool

    @ObservedObject private var manager = CaffeinateManager.shared

    private let columns = [GridItem(.adaptive(minimum: 56), spacing: 8)]

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Caffeinate")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Toggle(
                    "",
                    isOn: Binding(
                        get: { manager.isActive },
                        set: { isOn in
                            if isOn {
                                manager.activate(duration: nil, keepDisplayAwake: keepDisplayAwake)
                            } else {
                                manager.deactivate()
                            }
                        }
                    )
                )
                .toggleStyle(SwitchToggleStyle(tint: .blue))
                .labelsHidden()
            }

            HStack(spacing: 12) {
                Image(systemName: manager.isActive ? "cup.and.heat.waves.fill" : "cup.and.saucer")
                    .font(.system(size: 24))
                    .foregroundStyle(manager.isActive ? .orange : .gray)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 32)

                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(statusText(now: context.date))
                        .font(.system(size: 12))
                        .foregroundStyle(.gray)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if !durations.isEmpty {
                SystemMonitorDivider()

                VStack(spacing: 8) {
                    SystemMonitorSectionTitle("Keep Awake For")
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(durations, id: \.self) { minutes in
                            durationButton(
                                CaffeinateFormat.duration(minutes: minutes),
                                isSelected: manager.isActive
                                    && manager.duration == TimeInterval(minutes * 60)
                            ) {
                                manager.activate(
                                    duration: TimeInterval(minutes * 60),
                                    keepDisplayAwake: keepDisplayAwake)
                            }
                        }
                        durationButton("∞", isSelected: manager.isActive && manager.duration == nil) {
                            manager.activate(duration: nil, keepDisplayAwake: keepDisplayAwake)
                        }
                    }
                }
            }
        }
        .frame(width: 220)
        .padding(24)
        .animation(.easeInOut(duration: 0.15), value: manager.isActive)
    }

    private func statusText(now: Date) -> String {
        guard manager.isActive else { return "Your Mac sleeps as usual." }
        let subject =
            manager.keepsDisplayAwake
            ? "Keeping your Mac and display awake"
            : "Keeping your Mac awake; the display can still sleep"
        guard let endDate = manager.endDate else { return "\(subject) until turned off." }
        let time = endDate.formatted(date: .omitted, time: .shortened)
        let remaining = CaffeinateFormat.remaining(until: endDate, now: now)
        return "\(subject) until \(time) (\(remaining) left)."
    }

    private func durationButton(
        _ title: String, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.blue : Color.gray.opacity(0.3)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
