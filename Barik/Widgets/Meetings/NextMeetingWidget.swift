import EventKit
import SwiftUI

struct NextMeetingWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var settings: NextMeetingSettings { NextMeetingSettings(config: configProvider.config) }

    @ObservedObject private var calendarManager = CalendarManager.shared
    @ObservedObject private var clock = MeetingClock.shared
    @State private var rect = CGRect()

    var body: some View {
        if let event = MeetingAgenda(
            calendarManager: calendarManager, settings: settings, now: clock.now
        ).featured {
            meetingView(event)
        }
    }

    private func meetingView(_ event: EKEvent) -> some View {
        let link = calendarManager.meetingLink(for: event)
        // Accent from 5 minutes before the start until the meeting ends.
        let urgent = event.startDate.timeIntervalSince(clock.now) <= EventUrgency.soonWindow

        return HStack(spacing: 6) {
            Image(systemName: link == nil ? "calendar" : "video.fill")
                .font(.system(size: 12))
                .foregroundStyle(urgent ? Color.accentColor : Color.foregroundOutside)
            Text(truncatedTitle(event.title ?? "Untitled Event"))
                .lineLimit(1)
            Text(MeetingAgenda.relativeText(for: event, now: clock.now))
                .foregroundStyle(urgent ? Color.accentColor : Color.foregroundOutside)
                .opacity(urgent ? 1 : 0.7)
            if let link {
                Button {
                    link.join()
                } label: {
                    Text("Join")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(urgent ? Color.white : Color.foregroundOutside)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(
                                urgent ? Color.accentColor : Color.foregroundOutside.opacity(0.2))
                        )
                }
                .buttonStyle(.plain)
                .help("Join \(link.service.displayName)")
            }
        }
        .font(.headline)
        .foregroundStyle(.foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .monospacedDigit()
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
            MenuBarPopup.show(rect: rect, id: "nextmeeting") {
                NextMeetingPopup(configProvider: configProvider)
            }
        }
    }

    private func truncatedTitle(_ title: String) -> String {
        guard title.count > settings.maxTitleLength else { return title }
        return String(title.prefix(settings.maxTitleLength)) + "…"
    }
}

struct NextMeetingWidget_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            NextMeetingWidget()
                .environmentObject(ConfigProvider(config: ConfigData()))
        }.frame(width: 500, height: 100)
    }
}
