import AppKit
import EventKit
import Foundation

enum MeetingService {
    case googleMeet, zoom, teams, webex

    var displayName: String {
        switch self {
        case .googleMeet: return "Google Meet"
        case .zoom: return "Zoom"
        case .teams: return "Teams"
        case .webex: return "Webex"
        }
    }
}

/// A video-call link found in a calendar event.
struct MeetingLink: Equatable {
    let url: URL
    let service: MeetingService

    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The first meeting link in the event's URL, location or notes, in that order.
    static func detect(in event: EKEvent) -> MeetingLink? {
        webLinks(in: event).lazy.compactMap(MeetingLink.init(url:)).first
    }

    /// Every web link in the event's URL, location and notes, without duplicates.
    static func webLinks(in event: EKEvent) -> [URL] {
        var links: [URL] = []
        func append(_ url: URL) {
            let unwrapped = unwrapRedirect(url)
            guard let scheme = unwrapped.scheme?.lowercased(),
                scheme == "https" || scheme == "http",
                !links.contains(unwrapped)
            else { return }
            links.append(unwrapped)
        }
        if let url = event.url {
            append(url)
        }
        for text in [event.location, event.notes] {
            guard let text, !text.isEmpty, let linkDetector else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in linkDetector.matches(in: text, range: range) {
                if let url = match.url {
                    append(url)
                }
            }
        }
        return links
    }

    init?(url: URL) {
        guard
            var components = URLComponents(
                url: Self.unwrapRedirect(url), resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            components.user == nil, components.password == nil,
            let host = components.host?.lowercased()
        else { return nil }
        // Links typed without a scheme are detected as http; every service serves https.
        components.scheme = "https"
        guard let canonical = components.url else { return nil }

        let path = components.path.split(separator: "/").map { $0.lowercased() }
        let service: MeetingService
        if host == "meet.google.com", Self.isMeetPath(path) {
            service = .googleMeet
        } else if Self.host(host, matchesAnyOf: ["zoom.us", "zoomgov.com"]),
            Self.isZoomPath(path)
        {
            service = .zoom
        } else if Self.host(
            host, matchesAnyOf: ["teams.microsoft.com", "teams.live.com", "teams.microsoft.us"]),
            Self.isTeamsPath(path)
        {
            service = .teams
        } else if Self.host(host, matchesAnyOf: ["webex.com"]), Self.isWebexPath(path) {
            service = .webex
        } else {
            return nil
        }
        self.url = canonical
        self.service = service
    }

    /// Opens the call, in the native Zoom or Teams app when one is installed.
    func join() {
        NSWorkspace.shared.open(nativeAppURL ?? url)
    }

    private var nativeAppURL: URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let path = components.path.split(separator: "/").map(String.init)
        switch service {
        case .zoom:
            // https://<host>/j/<id>?pwd=<pwd> → zoommtg://<host>/join?action=join&confno=<id>&pwd=<pwd>
            guard path.count >= 2, path[0] == "j" else { return nil }
            var items = [
                URLQueryItem(name: "action", value: "join"),
                URLQueryItem(name: "confno", value: path[1]),
            ]
            if let pwd = components.queryItems?.first(where: { $0.name == "pwd" }) {
                items.append(pwd)
            }
            components.scheme = "zoommtg"
            components.path = "/join"
            components.queryItems = items
        case .teams:
            components.scheme = "msteams"
        case .googleMeet, .webex:
            return nil
        }
        guard let appURL = components.url,
            NSWorkspace.shared.urlForApplication(toOpen: appURL) != nil
        else { return nil }
        return appURL
    }

    /// Outlook Safe Links and Google redirect links wrap the real URL in a query parameter.
    private static func unwrapRedirect(_ url: URL) -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let host = components.host?.lowercased()
        else { return url }
        let parameter: String
        if host.hasSuffix("safelinks.protection.outlook.com") {
            parameter = "url"
        } else if host == "www.google.com" || host == "google.com",
            components.path == "/url"
        {
            parameter = "q"
        } else {
            return url
        }
        guard let value = components.queryItems?.first(where: { $0.name == parameter })?.value,
            let target = URL(string: value)
        else { return url }
        return target
    }

    private static func host(_ host: String, matchesAnyOf roots: [String]) -> Bool {
        roots.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    private static func isMeetPath(_ path: [String]) -> Bool {
        guard let first = path.first else { return false }
        if first == "lookup" {
            return path.count >= 2
        }
        return first != "new" && first != "landing"
    }

    private static func isZoomPath(_ path: [String]) -> Bool {
        guard let first = path.first else { return false }
        switch first {
        case "j", "my", "s", "w":
            return path.count >= 2
        case "wc":
            return path.contains("join") || path.contains("j")
        default:
            return false
        }
    }

    private static func isTeamsPath(_ path: [String]) -> Bool {
        guard let first = path.first else { return false }
        if first == "meet" {
            return path.count >= 2
        }
        return first == "l" && path.count >= 3
            && (path[1] == "meetup-join" || path[1] == "meet")
    }

    private static func isWebexPath(_ path: [String]) -> Bool {
        path.contains { ["j.php", "meet", "join", "wbxmjs"].contains($0) }
    }
}

/// How close an event is: `soon` in the 5 minutes before it starts,
/// `started` in the first 2 minutes after.
enum EventUrgency: Equatable {
    case none, soon, started

    static let soonWindow: TimeInterval = 5 * 60
    static let startedWindow: TimeInterval = 2 * 60

    init(event: EKEvent, now: Date) {
        let untilStart = event.startDate.timeIntervalSince(now)
        if event.isAllDay {
            self = .none
        } else if untilStart > 0, untilStart <= Self.soonWindow {
            self = .soon
        } else if untilStart <= 0, -untilStart <= Self.startedWindow {
            self = .started
        } else {
            self = .none
        }
    }
}
