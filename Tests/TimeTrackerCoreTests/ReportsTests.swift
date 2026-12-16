import XCTest
@testable import TimeTrackerCore

final class ReportsTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2 // Monday
        return c
    }()

    /// Monday-first weeks in UTC: ends Sunday at midnight.
    private let utcWeek = WeekSettings(endWeekday: 1, endMinute: 1440, timeZoneID: "UTC")

    private func date(_ s: String) -> Date { TimeJSON.date(from: s)! }

    func testWeekAndDays() {
        // Wednesday 16 Dec 2026.
        let week = utcWeek.week(containing: date("2026-12-16T12:00:00Z"))
        XCTAssertEqual(week.start, date("2026-12-14T00:00:00Z"))
        XCTAssertEqual(week.end, date("2026-12-21T00:00:00Z"))
        let days = Reports.days(in: week, calendar: calendar)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.first?.start, week.start)
        XCTAssertEqual(days.last?.end, week.end)
    }

    func testTotalsSplitAcrossMidnightAndSkipDeleted() {
        let a = UUID(), b = UUID()
        let entries = [
            TimeEntry(projectID: a, start: date("2026-12-14T23:00:00Z"), end: date("2026-12-15T01:00:00Z")),
            TimeEntry(projectID: b, start: date("2026-12-15T09:00:00Z"), end: date("2026-12-15T09:30:00Z")),
            TimeEntry(projectID: b, start: date("2026-12-15T10:00:00Z"), end: date("2026-12-15T11:00:00Z"),
                      deletedAt: date("2026-12-15T12:00:00Z")),
        ]
        let days = Reports.days(in: utcWeek.week(containing: date("2026-12-15T00:00:00Z")),
                                calendar: calendar)
        XCTAssertEqual(Reports.totals(entries, in: days[0])[a], 3600)
        let tuesday = Reports.totals(entries, in: days[1])
        XCTAssertEqual(tuesday[a], 3600)
        XCTAssertEqual(tuesday[b], 1800)
    }

    func testRunningEntryCountsToNow() {
        let a = UUID()
        let e = TimeEntry(projectID: a, start: date("2026-12-16T09:00:00Z"))
        let day = calendar.dateInterval(of: .day, for: e.start)!
        let totals = Reports.totals([e], in: day, now: date("2026-12-16T09:45:00Z"))
        XCTAssertEqual(totals[a], 2700)
    }

    func testCSVClipsToRangeAndEscapes() {
        let a = UUID()
        let entries = [
            TimeEntry(projectID: a, start: date("2026-12-13T23:00:00Z"), end: date("2026-12-14T01:30:00Z"),
                      note: "Late, \"urgent\" fix"),
            TimeEntry(projectID: a, start: date("2026-12-15T09:00:00Z"), end: date("2026-12-15T10:00:00Z"),
                      note: "=SUM(A1)"),
            TimeEntry(projectID: a, start: date("2026-12-22T09:00:00Z"), end: date("2026-12-22T10:00:00Z")),
        ]
        let range = DateInterval(start: date("2026-12-14T00:00:00Z"), end: date("2026-12-21T00:00:00Z"))
        let csv = CSVExport.csv(entries: entries, range: range, projectName: { _ in "Client, Inc" },
                                timeZone: TimeZone(identifier: "UTC")!)
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines, [
            "Project,Date,Start,End,Hours,Duration,Note",
            "\"Client, Inc\",2026-12-14,00:00,01:30,1.50,1:30,\"Late, \"\"urgent\"\" fix\"",
            "\"Client, Inc\",2026-12-15,09:00,10:00,1.00,1:00,'=SUM(A1)",
            "Total,,,,2.50,2:30,",
        ])
    }

    func testRunningEntryInCSVHasBlankEnd() {
        let a = UUID()
        let now = date("2026-12-16T10:00:00Z")
        let e = TimeEntry(projectID: a, start: date("2026-12-16T09:00:00Z"))
        let range = DateInterval(start: date("2026-12-16T00:00:00Z"), end: date("2026-12-17T00:00:00Z"))
        let csv = CSVExport.csv(entries: [e], range: range, projectName: { _ in "A" }, now: now,
                                timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(csv.contains("A,2026-12-16,09:00,,1.00,1:00,\r\n"))
    }

    func testMonthBreaksIntoWeeksClippedToMonth() {
        let month = ReportPeriod.month.interval(containing: date("2026-12-16T12:00:00Z"), settings: utcWeek)
        XCTAssertEqual(month.start, date("2026-12-01T00:00:00Z"))
        XCTAssertEqual(month.end, date("2027-01-01T00:00:00Z"))
        let weeks = ReportPeriod.month.subdivisions(of: month, settings: utcWeek)
        // Tue 1 Dec 2026 ... Thu 31 Dec 2026 (Monday-first weeks).
        XCTAssertEqual(weeks.count, 5)
        XCTAssertEqual(weeks.first?.start, month.start)
        XCTAssertEqual(weeks.first?.end, date("2026-12-07T00:00:00Z"))
        XCTAssertEqual(weeks.last?.end, month.end)
        XCTAssertEqual(ReportPeriod.day.subdivisions(of: month, settings: utcWeek), [])
    }

    func testShift() {
        let d = date("2026-12-16T12:00:00Z")
        XCTAssertEqual(ReportPeriod.week.shift(d, by: -1, settings: utcWeek), date("2026-12-09T12:00:00Z"))
        XCTAssertEqual(ReportPeriod.month.shift(d, by: 1, settings: utcWeek), date("2027-01-16T12:00:00Z"))
    }

    func testCustomWeekEndFridayFivePMLondon() {
        // Week ends Friday 17:00 London (= 17:00 UTC in December).
        let settings = WeekSettings(endWeekday: 6, endMinute: 17 * 60, timeZoneID: "Europe/London")
        // Wed 16 Dec -> week is Fri 11 Dec 17:00 to Fri 18 Dec 17:00.
        let week = settings.week(containing: date("2026-12-16T12:00:00Z"))
        XCTAssertEqual(week.start, date("2026-12-11T17:00:00Z"))
        XCTAssertEqual(week.end, date("2026-12-18T17:00:00Z"))
        // Exactly at the boundary belongs to the next week.
        XCTAssertEqual(settings.week(containing: date("2026-12-18T17:00:00Z")).start, date("2026-12-18T17:00:00Z"))
        // Just before belongs to this one.
        XCTAssertEqual(settings.week(containing: date("2026-12-18T16:59:00Z")).end, date("2026-12-18T17:00:00Z"))
        let days = ReportPeriod.week.subdivisions(of: week, settings: settings)
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days[1].start, date("2026-12-12T17:00:00Z"))
    }

    func testWeekAcrossDSTIsSevenCalendarDays() {
        // New York, week ends Sunday midnight; DST ends Sun 1 Nov 2026.
        let settings = WeekSettings(endWeekday: 1, endMinute: 1440, timeZoneID: "America/New_York")
        let week = settings.week(containing: date("2026-10-28T12:00:00Z"))
        XCTAssertEqual(week.start, date("2026-10-26T04:00:00Z")) // Mon 00:00 EDT
        XCTAssertEqual(week.end, date("2026-11-02T05:00:00Z"))   // Mon 00:00 EST
    }

    func testCSVWithSecondTimeZone() {
        let a = UUID()
        let e = TimeEntry(projectID: a, start: date("2026-12-15T09:00:00Z"), end: date("2026-12-15T10:00:00Z"))
        let range = DateInterval(start: date("2026-12-14T00:00:00Z"), end: date("2026-12-21T00:00:00Z"))
        let csv = CSVExport.csv(entries: [e], range: range, projectName: { _ in "A" },
                                timeZone: TimeZone(identifier: "Europe/Paris")!,
                                secondTimeZone: TimeZone(identifier: "America/New_York")!)
        let lines = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines, [
            "Project,Date (Europe/Paris),Start (Europe/Paris),End (Europe/Paris),Date (America/New_York),Start (America/New_York),End (America/New_York),Hours,Duration,Note",
            "A,2026-12-15,10:00,11:00,2026-12-15,04:00,05:00,1.00,1:00,",
            "Total,,,,,,,1.00,1:00,",
        ])
    }
}
