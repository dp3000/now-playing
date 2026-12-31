import Foundation

enum RecapPeriod: String, CaseIterable, Identifiable {
    case sinceShare = "Since last share"
    case today = "Today"
    case week = "Last 7 days"
    case custom = "Custom dates"

    var id: Self { self }

    func includes(_ listen: Listen, now: Date, calendar: Calendar, lastShare: Date?,
                  start: Date, end: Date) -> Bool {
        let today = RecapDate.key(now, in: calendar)
        switch self {
        case .sinceShare:
            guard let lastShare else { return true }
            return listen.shareBoundary > lastShare
        case .today: return listen.day == today
        case .week:
            let first = calendar.date(byAdding: .day, value: -6, to: now)!
            return listen.day >= RecapDate.key(first, in: calendar) && listen.day <= today
        case .custom:
            return listen.day >= RecapDate.key(start, in: calendar) && listen.day <= RecapDate.key(end, in: calendar)
        }
    }
}

extension Listen {
    // Upgraded histories only know the local day and hour. Resolve them consistently
    // even if the Mac subsequently travels to a different time zone.
    var shareBoundary: Date {
        if let qualifiedAt { return qualifiedAt }
        if let startedAt { return startedAt }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return .distantPast }
        return Calendar(identifier: .gregorian).date(from: DateComponents(
            timeZone: TimeZone(secondsFromGMT: 0), year: parts[0], month: parts[1], day: parts[2],
            hour: hour)) ?? .distantPast
    }
}

enum ShareDestination: String, CaseIterable, Identifiable {
    case x = "X", facebook = "Facebook", instagram = "Instagram", tiktok = "TikTok", system = "More…"
    var id: Self { self }
    var action: String {
        switch self {
        case .x: return "Open in X"
        case .system: return "Share…"
        default: return "Copy text & open \(rawValue)"
        }
    }

    var hint: String {
        switch self {
        case .x: return "The caption goes to X in a browser URL. Review it there before posting."
        case .facebook: return "Start a post, paste your caption and attach the card if you like."
        case .instagram: return "Create a post, add the saved card and paste your caption."
        case .tiktok: return "Save the card and use Photo mode on your phone. Paste the caption when posting."
        case .system: return "Pick a Mac sharing service. Some services only accept one attachment."
        }
    }

    func url(caption: String) -> URL? {
        switch self {
        case .facebook: return URL(string: "https://www.facebook.com/")
        case .instagram: return URL(string: "https://www.instagram.com/")
        case .tiktok: return URL(string: "https://www.tiktok.com/")
        case .system: return nil
        case .x:
            var intent = URLComponents()
            intent.scheme = "https"
            intent.host = "x.com"
            intent.path = "/intent/tweet"
            intent.queryItems = [URLQueryItem(name: "text", value: caption)]
            intent.percentEncodedQuery = intent.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return intent.url
        }
    }
}
