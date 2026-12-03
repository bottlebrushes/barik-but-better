import AppKit
import Combine
import EventKit
import Foundation

/// Shared calendar data source for the time and next-meeting widgets.
///
/// Refreshes run on a background queue and are driven by `EKEventStoreChanged`,
/// day and time-zone changes, wake from sleep, config changes and a one-shot
/// timer set for the moment the next listed event ends — there is no polling.
/// Access is requested only while it is undetermined, so a granted or refused
/// permission never prompts again. Canceled and declined events are skipped.
final class CalendarManager: ObservableObject {
    static let shared = CalendarManager()

    /// How far ahead `upcomingEvents` reaches.
    static let upcomingWindow: TimeInterval = 7 * 24 * 60 * 60

    @Published private(set) var nextEvent: EKEvent?
    @Published private(set) var todaysEvents: [EKEvent] = []
    @Published private(set) var tomorrowsEvents: [EKEvent] = []
    /// Events that have not ended and start within `upcomingWindow`, sorted by start.
    @Published private(set) var upcomingEvents: [EKEvent] = []
    @Published private(set) var allCalendars: [EKCalendar] = []
    @Published private(set) var meetingLinks: [String: MeetingLink] = [:]

    let eventStore = EKEventStore()
    private let fetchQueue = DispatchQueue(label: "barik.calendar-manager", qos: .utility)
    private var filter = CalendarFilter.fromConfig()
    private var isMonitoring = false
    private var isRequestingAccess = false
    private var debounceTimer: Timer?
    private var boundaryTimer: Timer?
    private var configCancellable: AnyCancellable?

    private init() {
        // Re-fetch when the time widget's calendar allow/deny lists change.
        configCancellable = ConfigManager.shared.$config
            .dropFirst()
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let newFilter = CalendarFilter.fromConfig()
                guard newFilter != self.filter else { return }
                self.filter = newFilter
                self.refresh()
            }

        observe(NotificationCenter.default, .NSCalendarDayChanged) { [weak self] in
            self?.refresh()
        }
        observe(NotificationCenter.default, .NSSystemTimeZoneDidChange) { [weak self] in
            self?.refresh()
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) {
            [weak self] in
            self?.ensureAccess()
            self?.refresh()
        }

        ensureAccess()
    }

    /// The Meet/Zoom/Teams/Webex link of a fetched event, detected off the main thread.
    func meetingLink(for event: EKEvent) -> MeetingLink? {
        meetingLinks[Self.linkKey(for: event)]
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ handler: @escaping () -> Void
    ) {
        _ = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            handler()
        }
    }

    private func ensureAccess() {
        guard !isMonitoring else { return }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            startMonitoring()
        case .notDetermined:
            guard !isRequestingAccess else { return }
            isRequestingAccess = true
            eventStore.requestFullAccessToEvents { [weak self] granted, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isRequestingAccess = false
                    if granted {
                        self.startMonitoring()
                    } else {
                        print("Calendar access not granted: \(String(describing: error))")
                    }
                }
            }
        default:
            // Denied, restricted or write-only: never prompt again.
            break
        }
    }

    private func startMonitoring() {
        isMonitoring = true
        _ = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: eventStore, queue: .main
        ) { [weak self] _ in
            self?.scheduleRefresh()
        }
        refresh()
    }

    /// Coalesces bursts of store-change notifications (e.g. during a sync).
    private func scheduleRefresh() {
        debounceTimer?.invalidate()
        debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) {
            [weak self] _ in
            self?.refresh()
        }
    }

    private func refresh() {
        guard isMonitoring else { return }
        let filter = filter
        fetchQueue.async { [weak self] in
            guard let self else { return }
            let snapshot = Self.fetchSnapshot(
                from: self.eventStore, filter: filter, now: Date())
            DispatchQueue.main.async {
                self.apply(snapshot)
            }
        }
    }

    private func apply(_ snapshot: Snapshot) {
        allCalendars = snapshot.allCalendars
        todaysEvents = snapshot.today
        tomorrowsEvents = snapshot.tomorrow
        upcomingEvents = snapshot.upcoming
        nextEvent = snapshot.next
        meetingLinks = snapshot.meetingLinks

        boundaryTimer?.invalidate()
        let delay = max(snapshot.nextBoundary.timeIntervalSinceNow, 0) + 1
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        boundaryTimer = timer
    }

    private struct Snapshot {
        var allCalendars: [EKCalendar] = []
        var today: [EKEvent] = []
        var tomorrow: [EKEvent] = []
        var upcoming: [EKEvent] = []
        var next: EKEvent?
        var meetingLinks: [String: MeetingLink] = [:]
        /// When the lists above next change on their own: an event ending, or midnight.
        var nextBoundary: Date
    }

    private static func fetchSnapshot(
        from store: EKEventStore, filter: CalendarFilter, now: Date
    ) -> Snapshot {
        let allCalendars = store.calendars(for: .event)
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        guard
            let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
            let startOfDayAfter = calendar.date(byAdding: .day, value: 1, to: startOfTomorrow)
        else {
            return Snapshot(
                allCalendars: allCalendars, nextBoundary: now.addingTimeInterval(60 * 60))
        }

        var snapshot = Snapshot(allCalendars: allCalendars, nextBoundary: startOfTomorrow)
        let calendars = allCalendars.filter(filter.includes)
        // An empty calendar list would make the predicate match every calendar.
        guard !calendars.isEmpty else { return snapshot }

        let upcomingEnd = now.addingTimeInterval(upcomingWindow)
        let predicate = store.predicateForEvents(
            withStart: startOfToday, end: max(startOfDayAfter, upcomingEnd),
            calendars: calendars)
        let events = store.events(matching: predicate)
            .filter(isAttending)
            .sorted { $0.startDate < $1.startDate }

        snapshot.today = events.filter { $0.startDate < startOfTomorrow && $0.endDate >= now }
        snapshot.tomorrow = events.filter {
            $0.startDate < startOfDayAfter && $0.endDate > startOfTomorrow
        }
        snapshot.upcoming = events.filter { $0.endDate > now && $0.startDate < upcomingEnd }

        let remainingToday = snapshot.today.filter { $0.endDate > now }
        snapshot.next = remainingToday.first { !$0.isAllDay } ?? remainingToday.first

        for event in events {
            if let link = MeetingLink.detect(in: event) {
                snapshot.meetingLinks[linkKey(for: event)] = link
            }
            if event.endDate > now, event.endDate < snapshot.nextBoundary {
                snapshot.nextBoundary = event.endDate
            }
        }
        return snapshot
    }

    /// Skips canceled events and invitations the current user declined.
    private static func isAttending(_ event: EKEvent) -> Bool {
        guard event.status != .canceled else { return false }
        let me = event.attendees?.first { $0.isCurrentUser }
        return me?.participantStatus != .declined
    }

    /// Occurrences of a recurring event share an identifier, so the start date disambiguates.
    private static func linkKey(for event: EKEvent) -> String {
        "\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSinceReferenceDate)"
    }
}

/// The time widget's `calendar.allow-list` / `calendar.deny-list` (calendar identifiers).
private struct CalendarFilter: Equatable {
    var allowList: [String]
    var denyList: [String]

    static func fromConfig() -> CalendarFilter {
        let calendarConfig = ConfigManager.shared.globalWidgetConfig(for: "default.time")[
            "calendar"]?.dictionaryValue
        func list(_ key: String) -> [String] {
            calendarConfig?[key]?.arrayValue?.compactMap { $0.stringValue }
                .filter { !$0.isEmpty } ?? []
        }
        return CalendarFilter(allowList: list("allow-list"), denyList: list("deny-list"))
    }

    func includes(_ calendar: EKCalendar) -> Bool {
        (allowList.isEmpty || allowList.contains(calendar.calendarIdentifier))
            && !denyList.contains(calendar.calendarIdentifier)
    }
}
