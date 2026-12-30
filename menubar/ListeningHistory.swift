import Foundation

struct Playback: Codable, Equatable {
    let title: String
    let artist: String
    let album: String
    let position: TimeInterval?
    let duration: TimeInterval?
    let playing: Bool

    func isSameTrack(as other: Playback) -> Bool {
        title == other.title && artist == other.artist && album == other.album
    }
}

struct Listen: Codable, Equatable {
    let day: String
    let hour: Int
    let title: String
    let artist: String
    var seconds: TimeInterval = 0
}

enum RecapDate {
    // Store the calendar date and period where the listen happened, even if the Mac travels.
    static func key(_ date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func label(_ day: String, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day) else { return day }
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func cutoff(_ now: Date, in calendar: Calendar) -> String {
        let offset = calendar.component(.hour, from: now) < 8 ? -2 : -1
        return key(calendar.date(byAdding: .day, value: offset, to: now)!, in: calendar)
    }
}

struct ListeningHistory: Codable {
    private struct Session: Codable {
        var sample: Playback
        var listen: Listen
        var qualified: Bool { listen.seconds >= min(30, (sample.duration ?? 60) / 2) }
    }

    private var completed: [Listen] = []
    private var current: Session?
    // Never charge time while the process wasn't running, asleep or unable to read Music.
    private var observedAt: Date?
    private enum CodingKeys: CodingKey { case completed, current }

    var plays: [Listen] {
        guard let current, current.qualified else { return completed }
        return completed + [current.listen]
    }

    mutating func suspend() { observedAt = nil }

    mutating func finish() {
        if let current, current.qualified { completed.append(current.listen) }
        current = nil
        suspend()
    }

    // The timer is a fallback for missed Music events. Count observed wall time, never
    // the full position delta (a seek), and never infer play time across a long gap.
    @discardableResult
    mutating func observe(_ next: Playback?, at now: Date, calendar: Calendar) -> Bool {
        let elapsed = observedAt.map { now.timeIntervalSince($0) } ?? 0
        let interval = (0...45).contains(elapsed) ? elapsed : 0
        let prior = current
        var newPlaySeconds: TimeInterval = 0
        if var active = current {
            let old = active.sample
            let same = next.map { old.isSameTrack(as: $0) } ?? false
            var replay = false
            var credit = old.playing ? interval : 0
            if let position = old.position {
                if let length = old.duration {
                    credit = min(credit, max(0, length - position))
                }
                if same, let newPosition = next?.position {
                    // A loop looks like a return to the start as the previous play ends.
                    let nearEnd = old.duration.map { $0 - position <= interval + 2 } ?? false
                    replay = newPosition + 1 < position && newPosition <= interval + 2
                        && (nearEnd || newPosition < 2 && active.qualified)
                    if !replay && newPosition > 0 {
                        credit = min(credit, max(0, newPosition - position))
                    }
                }
            }
            if (!same || replay), old.playing, let position = next?.position, position <= interval {
                // Between polls part of the interval may already belong to the next play.
                newPlaySeconds = position
                credit = min(credit, interval - newPlaySeconds)
            }
            active.listen.seconds += credit
            current = active
            if same, !replay, let next {
                current?.sample = next
            } else {
                finish()
            }
        }
        if current == nil, let next, next.playing {
            func clean(_ text: String) -> String {
                text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
            let artist = clean(next.artist)
            let start = now.addingTimeInterval(-newPlaySeconds)
            let listen = Listen(day: RecapDate.key(start, in: calendar), hour: calendar.component(.hour, from: start),
                                title: clean(next.title), artist: artist.isEmpty ? "Unknown artist" : artist,
                                seconds: newPlaySeconds)
            current = Session(sample: next, listen: listen)
        }
        observedAt = now
        return current?.sample != prior?.sample || current?.listen != prior?.listen
    }

    // Keep today and the previous seven local days. Freeze a session that is still
    // paused across the morning cutoff so a published draft can never change beneath it.
    mutating func rollOver(before oldest: String, through cutoff: String) {
        if let current, current.listen.day <= cutoff { finish() }
        completed.removeAll { $0.day < oldest }
    }
}
