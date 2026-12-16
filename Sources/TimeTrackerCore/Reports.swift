import Foundation

/// Totals for the main window. Entries that cross midnight or a week boundary
/// are split, so each day only counts the time that fell inside it.
public enum Reports {
    /// The days of `interval`, each from midnight to midnight (DST-safe).
    public static func days(in interval: DateInterval, calendar: Calendar = .current) -> [DateInterval] {
        var result: [DateInterval] = []
        var cursor = calendar.startOfDay(for: interval.start)
        while cursor < interval.end {
            guard let day = calendar.dateInterval(of: .day, for: cursor) else { break }
            result.append(day)
            cursor = day.end
        }
        return result
    }

    /// Seconds per project inside `interval`. Deleted entries are ignored.
    public static func totals(
        _ entries: [TimeEntry], in interval: DateInterval, now: Date = Date()
    ) -> [UUID: TimeInterval] {
        var totals: [UUID: TimeInterval] = [:]
        for e in entries where !e.isDeleted {
            let d = e.duration(in: interval, now: now)
            if d > 0 { totals[e.projectID, default: 0] += d }
        }
        return totals
    }

    /// Entries (not deleted) that overlap `interval`, newest first.
    public static func entries(
        _ entries: [TimeEntry], overlapping interval: DateInterval, now: Date = Date()
    ) -> [TimeEntry] {
        entries
            .filter { !$0.isDeleted && $0.start < interval.end && ($0.end ?? now) > interval.start }
            .sorted { $0.start > $1.start }
    }
}

/// When a week ends, for weekly totals. Chosen in Settings, stored per device.
/// e.g. "Friday at 17:00, Europe/London" or the default "Sunday at midnight".
public struct WeekSettings: Codable, Equatable, Sendable {
    /// `Calendar` weekday: 1 = Sunday ... 7 = Saturday.
    public var endWeekday: Int
    /// Minutes after midnight on `endWeekday`, 1...1440 (1440 = end of that day).
    public var endMinute: Int
    /// IANA id like "Europe/London"; nil follows the Mac's time zone.
    public var timeZoneID: String?

    public static let standard = WeekSettings(endWeekday: 1, endMinute: 1440, timeZoneID: nil)

    public init(endWeekday: Int, endMinute: Int, timeZoneID: String? = nil) {
        self.endWeekday = min(max(endWeekday, 1), 7)
        self.endMinute = min(max(endMinute, 1), 1440)
        self.timeZoneID = timeZoneID
    }

    public var timeZone: TimeZone {
        timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
    }

    /// The user's calendar in the chosen time zone. Day and month boundaries use it too.
    public var calendar: Calendar {
        var c = Calendar.current
        c.timeZone = timeZone
        return c
    }

    /// The week containing `date`: from the previous week end (inclusive) to
    /// the next one (exclusive). Seven calendar days long, so DST-safe.
    public func week(containing date: Date) -> DateInterval {
        let cal = calendar
        let today = cal.startOfDay(for: date)
        var end: Date?
        for offset in -1...7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: today),
                  cal.component(.weekday, from: day) == endWeekday else { continue }
            let candidate = endMinute == 1440
                ? cal.date(byAdding: .day, value: 1, to: day)
                : cal.date(byAdding: .minute, value: endMinute, to: day)
            if let candidate, candidate > date { end = candidate; break }
        }
        let weekEnd = end ?? today.addingTimeInterval(7 * 86_400)
        let weekStart = cal.date(byAdding: .day, value: -7, to: weekEnd) ?? weekEnd.addingTimeInterval(-7 * 86_400)
        return DateInterval(start: weekStart, end: weekEnd)
    }
}

/// The span of time the main window shows: a day, a week or a month.
public enum ReportPeriod: String, CaseIterable, Identifiable, Sendable {
    case day, week, month

    public var id: String { rawValue }

    private var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }

    /// The day, week or month containing `date`.
    public func interval(containing date: Date, settings: WeekSettings = .standard) -> DateInterval {
        if self == .week { return settings.week(containing: date) }
        let cal = settings.calendar
        return cal.dateInterval(of: component, for: date)
            ?? DateInterval(start: cal.startOfDay(for: date), duration: 86_400)
    }

    /// `date` moved by `count` periods (negative goes back).
    public func shift(_ date: Date, by count: Int, settings: WeekSettings = .standard) -> Date {
        settings.calendar.date(byAdding: component, value: count, to: date) ?? date
    }

    /// How a period breaks down: a week into its seven days (24h slices from
    /// the week's start, so they line up with the week end time), a month into
    /// weeks clipped to the month. A day doesn't break down further.
    public func subdivisions(of interval: DateInterval, settings: WeekSettings = .standard) -> [DateInterval] {
        let cal = settings.calendar
        switch self {
        case .day:
            return []
        case .week:
            var result: [DateInterval] = []
            var cursor = interval.start
            while cursor < interval.end {
                let next = min(cal.date(byAdding: .day, value: 1, to: cursor) ?? interval.end, interval.end)
                result.append(DateInterval(start: cursor, end: next))
                cursor = next
            }
            return result
        case .month:
            var result: [DateInterval] = []
            var cursor = interval.start
            while cursor < interval.end {
                let week = settings.week(containing: cursor)
                let clipped = DateInterval(start: max(week.start, interval.start), end: min(week.end, interval.end))
                result.append(clipped)
                cursor = clipped.end
            }
            return result
        }
    }
}

/// CSV export of entries for a date range, one row per entry.
///
/// Entries are clipped to the range, so the exported hours add up to the
/// same totals the main window shows for that range.
public enum CSVExport {
    /// Columns: Project, Date, Start, End, [Date/Start/End in `secondTimeZone`], Hours, Duration, Note.
    /// Times are in `timeZone` (the Mac's), and repeated in `secondTimeZone`
    /// (e.g. an employer's) when that one differs.
    public static func csv(
        entries: [TimeEntry],
        range: DateInterval,
        projectName: (UUID) -> String,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        secondTimeZone: TimeZone? = nil
    ) -> String {
        let zones = [timeZone] + [secondTimeZone].compactMap { $0 }
            .filter { $0.identifier != timeZone.identifier }
        let formatters = zones.map { (date: formatter("yyyy-MM-dd", $0), time: formatter("HH:mm", $0)) }

        var header = ["Project"]
        for zone in zones {
            let suffix = zones.count > 1 ? " (\(zone.identifier))" : ""
            header += ["Date\(suffix)", "Start\(suffix)", "End\(suffix)"]
        }
        header += ["Hours", "Duration", "Note"]

        var rows = [header]
        let included = Reports.entries(entries, overlapping: range, now: now).reversed()
        var total: TimeInterval = 0
        for e in included {
            let start = max(e.start, range.start)
            let end = min(e.end ?? now, range.end)
            let stillRunning = e.isRunning && end == now
            let seconds = max(0, end.timeIntervalSince(start))
            total += seconds
            var row = [projectName(e.projectID)]
            for f in formatters {
                row += [f.date.string(from: start), f.time.string(from: start),
                        stillRunning ? "" : f.time.string(from: end)]
            }
            row += [hours(seconds), hoursMinutes(seconds), e.note ?? ""]
            rows.append(row)
        }
        rows.append(["Total"] + Array(repeating: "", count: zones.count * 3)
                    + [hours(total), hoursMinutes(total), ""])
        return rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// "1.50" (decimal hours, for invoicing).
    public static func hours(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds / 3600)
    }

    /// "1:30".
    public static func hoursMinutes(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    /// RFC 4180 quoting. Also neutralises leading = + - @ so spreadsheets
    /// don't run a project name or note as a formula.
    public static func escape(_ field: String) -> String {
        var f = field
        if let first = f.first, "=+-@".contains(first), Double(f) == nil { f = "'" + f }
        if f.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) {
            return "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return f
    }

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }
}
