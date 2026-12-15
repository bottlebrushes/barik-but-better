import EventKit
import SwiftUI

struct TimeWidget: View {
    @EnvironmentObject var configProvider: ConfigProvider
    var config: ConfigData { configProvider.config }
    var calendarConfig: ConfigData? { config["calendar"]?.dictionaryValue }

    var format: String { config["format"]?.stringValue ?? "E d, J:mm" }
    var timeZone: String? { config["time-zone"]?.stringValue }
    var label: String? { config["label"]?.stringValue }
    var clickAction: String { config["click-action"]?.stringValue ?? "calendar" }

    var calendarFormat: String {
        calendarConfig?["format"]?.stringValue ?? "J:mm"
    }
    /// A widget-level `show-events` (e.g. inline on a second clock) overrides `calendar.show-events`.
    var calendarShowEvents: Bool {
        config["show-events"]?.boolValue ?? calendarConfig?["show-events"]?.boolValue ?? true
    }
    /// `calendar.events-inline = true` puts the next event left of the clock on one line.
    var calendarEventsInline: Bool {
        calendarConfig?["events-inline"]?.boolValue ?? false
    }

    @State private var currentTime = Date()
    @ObservedObject private var calendarManager = CalendarManager.shared

    @State private var rect = CGRect()

    private let timer = Timer.publish(every: 1, on: .main, in: .common)
        .autoconnect()

    private var nextEvent: EKEvent? {
        calendarShowEvents ? calendarManager.nextEvent : nil
    }

    var body: some View {
        let layout =
            calendarEventsInline
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            : AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
        layout {
            if calendarEventsInline, let nextEvent {
                inlineEventView(nextEvent)
            }
            HStack(spacing: 4) {
                if let label {
                    Text(label)
                        .opacity(0.6)
                }
                Text(formattedTime(pattern: format, from: currentTime))
                    .fontWeight(.semibold)
            }
            .fixedSize()
            if !calendarEventsInline, let nextEvent {
                eventLine(nextEvent)
            }
        }
        .font(.headline)
        .foregroundStyle(.foregroundOutside)
        .shadow(color: .foregroundShadowOutside, radius: 3)
        .onReceive(timer) { date in
            currentTime = date
        }
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        rect = geometry.frame(in: .global)
                    }
                    .onChange(of: geometry.frame(in: .global)) {
                        oldState, newState in
                        rect = newState
                    }
            }
        )
        .experimentalConfiguration(cornerRadius: 15)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .monospacedDigit()
        .onTapGesture {
            switch clickAction {
            case "notification-center":
                SystemUIHelper.openNotificationCenter()
            default:
                showCalendarPopup()
            }
        }
    }

    private func showCalendarPopup() {
        MenuBarPopup.show(rect: rect, id: "calendar") {
            CalendarPopup(
                calendarManager: calendarManager,
                configProvider: configProvider)
        }
    }

    /// The next event under the clock. When the bar is short of room the
    /// title gives way with an ellipsis; the start time stays.
    private func eventLine(_ event: EKEvent) -> some View {
        HStack(spacing: 0) {
            Text(event.title ?? "")
                .lineLimit(1)
            if !event.isAllDay {
                Text(" (\(formattedTime(pattern: calendarFormat, from: event.startDate)))")
                    .fixedSize()
            }
        }
        .opacity(0.8)
        .font(.subheadline)
    }

    /// Accent text in the 5 minutes before the event, an accent pill in the
    /// first 2 minutes after it starts. A click joins its meeting link.
    private func inlineEventView(_ event: EKEvent) -> some View {
        let urgency = EventUrgency(event: event, now: currentTime)
        let link = calendarManager.meetingLink(for: event)
        return HStack(spacing: 4) {
            if link != nil {
                Image(systemName: "video.fill")
                    .font(.caption)
            }
            Text(eventText(for: event, maxTitleLength: 40))
                .lineLimit(1)
        }
        .foregroundStyle(
            urgency == .started
                ? Color.white
                : urgency == .soon ? Color.accentColor : Color.foregroundOutside
        )
        .opacity(urgency == .none ? 0.8 : 1)
        .padding(.horizontal, urgency == .started ? 6 : 0)
        .background {
            if urgency == .started {
                Capsule().fill(Color.accentColor).padding(.vertical, -2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let link {
                link.join()
            } else {
                showCalendarPopup()
            }
        }
        .help(link.map { "Join \($0.service.displayName)" } ?? "")
    }

    // Format the current time.
    private func formattedTime(pattern: String, from time: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(pattern)

        if let timeZone = timeZone,
            let tz = TimeZone(identifier: timeZone)
        {
            formatter.timeZone = tz
        } else {
            formatter.timeZone = TimeZone.current
        }

        return formatter.string(from: time)
    }

    // Create text for the calendar event.
    private func eventText(for event: EKEvent, maxTitleLength: Int) -> String {
        let title = event.title ?? ""
        var text =
            title.count > maxTitleLength ? String(title.prefix(maxTitleLength)) + "…" : title
        if !event.isAllDay {
            text += " ("
            text += formattedTime(
                pattern: calendarFormat, from: event.startDate)
            text += ")"
        }
        return text
    }
}

struct TimeWidget_Previews: PreviewProvider {
    static var previews: some View {
        let provider = ConfigProvider(config: ConfigData())

        ZStack {
            TimeWidget()
                .environmentObject(provider)
        }.frame(width: 500, height: 100)
    }
}
