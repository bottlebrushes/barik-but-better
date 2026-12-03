import EventKit
import Foundation

/// The next-meeting widget's options, read from `[widgets.default.nextmeeting]`.
struct NextMeetingSettings {
    /// Only events with a Meet/Zoom/Teams/Webex link (`only-meetings`, default true).
    let onlyMeetings: Bool
    /// How far ahead to look for the next event (`lookahead-hours`, default 12, 1–168).
    let lookahead: TimeInterval
    /// Longest title shown in the bar (`max-title-length`, default 30).
    let maxTitleLength: Int

    init(config: ConfigData) {
        onlyMeetings = config["only-meetings"]?.boolValue ?? true
        let hours = min(max(config["lookahead-hours"]?.intValue ?? 12, 1), 168)
        lookahead = TimeInterval(hours) * 60 * 60
        maxTitleLength = max(config["max-title-length"]?.intValue ?? 30, 1)
    }
}

/// The event the widget features plus the ones after it.
struct MeetingAgenda {
    /// The in-progress event, or the next one once it is 5 minutes away
    /// (or when nothing is in progress).
    let featured: EKEvent?
    /// Later events within the lookahead, after `featured`.
    let later: [EKEvent]

    init(calendarManager: CalendarManager, settings: NextMeetingSettings, now: Date) {
        let horizon = now.addingTimeInterval(settings.lookahead)
        let candidates = calendarManager.upcomingEvents.filter {
            !$0.isAllDay && $0.endDate > now && $0.startDate <= horizon
                && (!settings.onlyMeetings || calendarManager.meetingLink(for: $0) != nil)
        }
        let inProgress = candidates.last { $0.startDate <= now }
        let upcoming = candidates.first { $0.startDate > now }

        let featured: EKEvent?
        if let upcoming,
            inProgress == nil
                || upcoming.startDate.timeIntervalSince(now) <= EventUrgency.soonWindow
        {
            featured = upcoming
        } else {
            featured = inProgress
        }
        self.featured = featured
        later = candidates.filter { $0.startDate > now && $0 !== featured }
    }

    /// "in 12m", "in 1h 5m", "now", "25m left".
    static func relativeText(for event: EKEvent, now: Date) -> String {
        let untilStart = event.startDate.timeIntervalSince(now)
        if untilStart > 0 {
            return "in \(durationText(untilStart))"
        }
        if -untilStart < 60 {
            return "now"
        }
        return "\(durationText(event.endDate.timeIntervalSince(now))) left"
    }

    private static func durationText(_ interval: TimeInterval) -> String {
        let minutes = max(Int((interval / 60).rounded(.up)), 1)
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        if hours >= 24 {
            return "\(hours / 24)d"
        }
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
}

/// Ticks every 10 seconds so countdowns advance and meetings enter the
/// lookahead even while the widget shows nothing.
final class MeetingClock: ObservableObject {
    static let shared = MeetingClock()

    @Published private(set) var now = Date()

    private init() {
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            self?.now = Date()
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
    }
}
