import EventKit
import SwiftUI

struct NextMeetingPopup: View {
    @ObservedObject var configProvider: ConfigProvider
    @ObservedObject private var calendarManager = CalendarManager.shared
    @ObservedObject private var clock = MeetingClock.shared

    private var settings: NextMeetingSettings { NextMeetingSettings(config: configProvider.config) }

    var body: some View {
        let agenda = MeetingAgenda(
            calendarManager: calendarManager, settings: settings, now: clock.now)

        VStack(alignment: .leading, spacing: 16) {
            if let event = agenda.featured {
                MeetingDetailView(
                    event: event,
                    link: calendarManager.meetingLink(for: event),
                    now: clock.now)
            } else {
                Text(emptyText)
                    .font(.system(size: 13))
                    .foregroundStyle(.gray)
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            if !agenda.later.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("LATER")
                    ForEach(Array(agenda.later.prefix(4).enumerated()), id: \.offset) { _, event in
                        LaterMeetingRow(
                            event: event,
                            link: calendarManager.meetingLink(for: event),
                            now: clock.now)
                    }
                }
            }
        }
        .frame(width: 300)
        .padding(24)
        .fontWeight(.semibold)
        .foregroundStyle(.white)
    }

    private var emptyText: String {
        let hours = Int(settings.lookahead / 3600)
        let kind = settings.onlyMeetings ? "meetings" : "events"
        return "No \(kind) in the next \(hours) \(hours == 1 ? "hour" : "hours")"
    }
}

private func sectionHeader(_ title: String) -> some View {
    Text(title)
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(.gray)
}

private func timeRangeText(for event: EKEvent) -> String {
    let day = DateFormatter()
    day.setLocalizedDateFormatFromTemplate("EEE MMM d")
    let time = DateFormatter()
    time.setLocalizedDateFormatFromTemplate("j:mm")
    return "\(day.string(from: event.startDate)), "
        + "\(time.string(from: event.startDate)) — \(time.string(from: event.endDate))"
}

private struct MeetingDetailView: View {
    let event: EKEvent
    let link: MeetingLink?
    let now: Date

    private var attendees: [EKParticipant] {
        (event.attendees ?? []).sorted { lhs, rhs in
            let lhsRank = statusRank(lhs.participantStatus)
            let rhsRank = statusRank(rhs.participantStatus)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return displayName(lhs).localizedCaseInsensitiveCompare(displayName(rhs))
                == .orderedAscending
        }
    }

    private var otherLinks: [URL] {
        MeetingLink.webLinks(in: event).filter { link == nil || MeetingLink(url: $0) != link }
    }

    private static let maxAttendeesShown = 8

    var body: some View {
        let attendees = self.attendees
        let otherLinks = self.otherLinks

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(event.calendar.cgColor))
                    .frame(width: 10, height: 10)
                Text(event.calendar.title)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                Spacer()
                Text(MeetingAgenda.relativeText(for: event, now: now))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(
                        event.startDate.timeIntervalSince(now) <= EventUrgency.soonWindow
                            ? .accentColor : .gray)
                    .monospacedDigit()
            }

            Text(event.title ?? "Untitled Event")
                .font(.system(size: 16, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)

            detailRow(icon: "clock", text: timeRangeText(for: event))

            if let location = event.location, !location.isEmpty {
                detailRow(icon: "location", text: location)
            }

            if let link {
                Button {
                    link.join()
                } label: {
                    HStack {
                        Image(systemName: "video.fill")
                            .font(.system(size: 13))
                        Text("Join \(link.service.displayName)")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }

            if !otherLinks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("LINKS")
                    ForEach(Array(otherLinks.prefix(6).enumerated()), id: \.offset) { _, url in
                        LinkRow(url: url)
                    }
                }
            }

            if !attendees.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("ATTENDEES (\(attendees.count))")
                    ForEach(
                        Array(attendees.prefix(Self.maxAttendeesShown).enumerated()),
                        id: \.offset
                    ) { _, attendee in
                        attendeeRow(attendee)
                    }
                    if attendees.count > Self.maxAttendeesShown {
                        Text("+\(attendees.count - Self.maxAttendeesShown) more")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                    }
                }
            }

            Button {
                openEventInCalendarApp(event: event)
            } label: {
                HStack {
                    Image(systemName: "calendar")
                        .font(.system(size: 12))
                    Text("Open in \(configuredCalendarAppName())")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color(event.calendar.cgColor).opacity(0.5))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(Color(event.calendar.cgColor))
                .frame(width: 14)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(2)
        }
    }

    private func attendeeRow(_ attendee: EKParticipant) -> some View {
        let (icon, color) = statusIcon(attendee.participantStatus)
        let isOrganizer = event.organizer.map { $0.url == attendee.url } ?? false
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundColor(color)
            Text(displayName(attendee) + (attendee.isCurrentUser ? " (you)" : ""))
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
            if isOrganizer {
                Text("organizer")
                    .font(.system(size: 10))
                    .foregroundColor(.gray)
            }
        }
    }

    private func displayName(_ participant: EKParticipant) -> String {
        if let name = participant.name, !name.isEmpty {
            return name
        }
        let address = participant.url.absoluteString
        return address.hasPrefix("mailto:") ? String(address.dropFirst(7)) : address
    }

    private func statusRank(_ status: EKParticipantStatus) -> Int {
        switch status {
        case .accepted: return 0
        case .tentative: return 1
        case .declined: return 3
        default: return 2
        }
    }

    private func statusIcon(_ status: EKParticipantStatus) -> (String, Color) {
        switch status {
        case .accepted: return ("checkmark.circle.fill", .green)
        case .declined: return ("xmark.circle.fill", .red)
        case .tentative: return ("questionmark.circle.fill", .orange)
        default: return ("circle", .gray)
        }
    }
}

private struct LinkRow: View {
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                Text((url.host ?? "") + url.path)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .buttonStyle(.plain)
        .help(url.absoluteString)
    }
}

private struct LaterMeetingRow: View {
    let event: EKEvent
    let link: MeetingLink?
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Color(event.calendar.cgColor))
                .frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title ?? "Untitled Event")
                    .font(.system(size: 12))
                    .lineLimit(1)
                Text(startText)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                    .monospacedDigit()
            }
            Spacer()
            if let link {
                Button {
                    link.join()
                } label: {
                    Image(systemName: "video.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Circle().fill(Color.white.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help("Join \(link.service.displayName)")
            }
        }
    }

    private var startText: String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(
            Calendar.current.isDate(event.startDate, inSameDayAs: now) ? "j:mm" : "EEE j:mm")
        return "\(formatter.string(from: event.startDate)) · "
            + MeetingAgenda.relativeText(for: event, now: now)
    }
}
