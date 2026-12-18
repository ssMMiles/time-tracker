import Foundation

/// A project you track time against.
///
/// Sync rules (shared with the sync Worker and any future Windows app):
/// - `id` is a UUID generated on the device that created the record.
/// - Every change bumps `updatedAt`; the newest `updatedAt` wins on merge.
/// - Deletes are soft: `deletedAt` is set (and `updatedAt` bumped) so the
///   delete itself can sync. Deleted records are hidden in the UI.
public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Optional free-text description.
    public var description: String?
    /// Optional "#RRGGBB" color for the UI.
    public var colorHex: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    /// Set when the project is marked done (Finish in the dropdown, or in the
    /// Edit window). Done projects are hidden from the dropdown but still shown
    /// in the Edit window, totals and exports. Clear it to reopen.
    public var doneAt: Date?
    /// Optional pay per hour, in `currencyCode`. Unset or 0 means no rate:
    /// the menu bar then shows time only.
    public var hourlyRate: Double?
    /// ISO 4217 code for `hourlyRate`, e.g. "USD". Nil means this Mac's currency.
    public var currencyCode: String?

    public init(
        id: UUID = UUID(),
        name: String,
        description: String? = nil,
        colorHex: String? = nil,
        createdAt: Date,
        updatedAt: Date? = nil,
        deletedAt: Date? = nil,
        doneAt: Date? = nil,
        hourlyRate: Double? = nil,
        currencyCode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
        self.doneAt = doneAt
        self.hourlyRate = hourlyRate
        self.currencyCode = currencyCode
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var isDone: Bool { doneAt != nil }

    /// True when the project has a usable hourly rate.
    public var hasRate: Bool { (hourlyRate ?? 0) > 0 }

    /// Money earned for `duration` at the hourly rate, or nil without one.
    public func earnings(for duration: TimeInterval) -> Double? {
        guard let rate = hourlyRate, rate > 0 else { return nil }
        return rate * duration / 3600
    }

    /// Colors new projects get, in order.
    public static let palette = [
        "#4F7CFF", "#2FB67C", "#F2994A", "#E05A8A", "#9B6CF2", "#1FB3C9", "#E0B43A", "#F25C54",
    ]

    /// `colorHex`, or a stable palette color picked from the id when unset.
    public var displayColorHex: String {
        if let colorHex { return colorHex }
        let sum = withUnsafeBytes(of: id.uuid) { $0.reduce(0) { $0 + Int($1) } }
        return Self.palette[sum % Self.palette.count]
    }
}

/// One block of time on a project. `end == nil` means the timer is running.
/// Same sync rules as `Project`.
public struct TimeEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var projectID: UUID
    public var start: Date
    public var end: Date?
    public var note: String?
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        projectID: UUID,
        start: Date,
        end: Date? = nil,
        note: String? = nil,
        updatedAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.start = start
        self.end = end
        self.note = note
        self.updatedAt = updatedAt ?? start
        self.deletedAt = deletedAt
    }

    public var isRunning: Bool { end == nil }
    public var isDeleted: Bool { deletedAt != nil }

    /// Total length; a running entry counts up to `now`.
    public func duration(now: Date = Date()) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start))
    }

    /// The part of this entry that falls inside `interval` (for per-day and
    /// per-week totals when an entry crosses midnight or a week boundary).
    public func duration(in interval: DateInterval, now: Date = Date()) -> TimeInterval {
        let entryEnd = end ?? now
        let lower = max(start, interval.start)
        let upper = min(entryEnd, interval.end)
        return max(0, upper.timeIntervalSince(lower))
    }
}

/// Everything stored on disk, as one JSON document.
public struct TimeData: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// Random per-install id, for the sync layer to identify this device.
    public var deviceID: UUID
    public var projects: [Project]
    public var entries: [TimeEntry]
    /// Local time the last successful sync started; local changes with a newer
    /// `updatedAt` are pushed on the next sync.
    public var lastSyncedAt: Date?
    /// Opaque position in the server's change feed, returned by the sync Worker.
    public var syncCursor: String?
    /// The project picked in the dropdown (this device only, never synced).
    public var selectedProjectID: UUID?
    /// When it was picked; the menu bar total counts time since then.
    public var selectedAt: Date?

    public init(
        schemaVersion: Int = TimeData.currentSchemaVersion,
        deviceID: UUID = UUID(),
        projects: [Project] = [],
        entries: [TimeEntry] = [],
        lastSyncedAt: Date? = nil,
        syncCursor: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.deviceID = deviceID
        self.projects = projects
        self.entries = entries
        self.lastSyncedAt = lastSyncedAt
        self.syncCursor = syncCursor
    }
}

/// JSON coding used on disk and over the wire: camelCase keys, dates as
/// ISO 8601 strings with milliseconds in UTC, e.g. "2026-12-16T07:30:00.123Z".
public enum TimeJSON {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let fallbackFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func string(from date: Date) -> String { formatter.string(from: date) }

    public static func date(from string: String) -> Date? {
        formatter.date(from: string) ?? fallbackFormatter.date(from: string)
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(string(from: date))
        }
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = date(from: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date: \(s)")
            }
            return date
        }
        return d
    }
}
