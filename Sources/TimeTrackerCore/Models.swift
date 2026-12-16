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
    /// Optional "#RRGGBB" color for the UI.
    public var colorHex: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String? = nil,
        createdAt: Date,
        updatedAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }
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
    /// Set by the sync layer after a successful sync.
    public var lastSyncedAt: Date?

    public init(
        schemaVersion: Int = TimeData.currentSchemaVersion,
        deviceID: UUID = UUID(),
        projects: [Project] = [],
        entries: [TimeEntry] = [],
        lastSyncedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.deviceID = deviceID
        self.projects = projects
        self.entries = entries
        self.lastSyncedAt = lastSyncedAt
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
