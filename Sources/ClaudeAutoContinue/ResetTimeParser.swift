import Foundation

/// Parses a usage/limit reset time out of a free-text limit message.
///
/// We could not capture a live 429 on this machine (auth currently returns 403), so
/// this handles the documented / historically-seen shapes and degrades to `nil` (the
/// caller then falls back to a fixed re-check interval). Patterns handled, in order:
///
///   1. Legacy pipe-epoch:   "...usage limit reached|1718380800"     (seconds or ms)
///   2. Short session window: "resets 12:30am (America/New_York)"     time-of-day
///   3. "...reset at 3pm"     (no timezone → use the local timezone)
///   4. Weekly / far-off:     "resets on Jun 20" / "Jun 20 at 9am" / "June 20, 2026"
enum ResetTimeParser {

    static func parse(_ message: String, now: Date = Date()) -> Date? {
        if let d = parseEpochPipe(message) { return d }

        let tz = parseTimeZone(message) ?? .current

        // Try an explicit calendar date first (weekly limits), then a bare time-of-day.
        if let d = parseExplicitDate(message, tz: tz, now: now) { return d }
        if let d = parseTimeOfDay(message, tz: tz, now: now) { return d }
        return nil
    }

    // MARK: 1. "…|<epoch>"

    private static func parseEpochPipe(_ s: String) -> Date? {
        guard let m = firstMatch(in: s, pattern: #"\|\s*(\d{9,13})"#), m.count >= 2 else { return nil }
        guard let raw = Double(m[1]) else { return nil }
        // 13 digits → milliseconds.
        let secs = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: secs)
    }

    // MARK: timezone

    private static func parseTimeZone(_ s: String) -> TimeZone? {
        // e.g. "(America/New_York)"
        if let m = firstMatch(in: s, pattern: #"\(([A-Za-z]+/[A-Za-z_]+)\)"#), m.count >= 2,
           let tz = TimeZone(identifier: m[1]) { return tz }
        // e.g. a bare abbreviation like "PST" / "EDT"
        if let m = firstMatch(in: s, pattern: #"\b([A-Z]{2,4}T)\b"#), m.count >= 2,
           let tz = TimeZone(abbreviation: m[1]) { return tz }
        return nil
    }

    // MARK: 2/3. bare time-of-day → next future occurrence

    private static func parseTimeOfDay(_ s: String, tz: TimeZone, now: Date) -> Date? {
        // "12:30am", "3pm", "9:05 PM"
        guard let m = firstMatch(in: s, pattern: #"(\d{1,2})(?::(\d{2}))?\s*([AaPp][Mm])"#),
              m.count >= 4, var hour = Int(m[1]) else { return nil }
        let minute = Int(m[2]) ?? 0
        let isPM = m[3].lowercased() == "pm"
        if hour == 12 { hour = isPM ? 12 : 0 } else if isPM { hour += 12 }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        guard var candidate = cal.date(from: comps) else { return nil }
        if candidate <= now { candidate = cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate }
        return candidate
    }

    // MARK: 4. explicit calendar date (weekly limits)

    private static func parseExplicitDate(_ s: String, tz: TimeZone, now: Date) -> Date? {
        // Pull a "<Month> <day>" (optionally a year and a time) out of the text.
        let monthPattern = #"(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+(\d{1,2})(?:,?\s+(\d{4}))?(?:\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*([AaPp][Mm]))?"#
        guard let m = firstMatch(in: s, pattern: monthPattern), m.count >= 3 else { return nil }

        let months = ["jan":1,"feb":2,"mar":3,"apr":4,"may":5,"jun":6,
                      "jul":7,"aug":8,"sep":9,"oct":10,"nov":11,"dec":12]
        guard let month = months[m[1].lowercased()], let day = Int(m[2]) else { return nil }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let nowYear = cal.component(.year, from: now)

        var comps = DateComponents()
        comps.month = month
        comps.day = day
        comps.year = (m.indices.contains(3) && !m[3].isEmpty) ? Int(m[3]) ?? nowYear : nowYear

        if m.indices.contains(4), !m[4].isEmpty, var hour = Int(m[4]) {
            let minute = (m.indices.contains(5) ? Int(m[5]) : nil) ?? 0
            let isPM = (m.indices.contains(6) ? m[6].lowercased() : "") == "pm"
            if hour == 12 { hour = isPM ? 12 : 0 } else if isPM { hour += 12 }
            comps.hour = hour; comps.minute = minute; comps.second = 0
        } else {
            comps.hour = 0; comps.minute = 0; comps.second = 0
        }

        guard var candidate = cal.date(from: comps) else { return nil }
        // If no explicit year and the date already passed, roll to next year.
        if (!m.indices.contains(3) || m[3].isEmpty), candidate < now {
            comps.year = nowYear + 1
            candidate = cal.date(from: comps) ?? candidate
        }
        return candidate
    }

    // MARK: regex helper

    /// Returns the full match at index 0 and capture groups at 1…n (empty string for
    /// groups that didn't participate). Returns nil if no match.
    private static func firstMatch(in s: String, pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        guard let match = re.firstMatch(in: s, options: [], range: range) else { return nil }
        var groups: [String] = []
        for i in 0..<match.numberOfRanges {
            if let r = Range(match.range(at: i), in: s) {
                groups.append(String(s[r]))
            } else {
                groups.append("")
            }
        }
        return groups
    }
}
