import AppKit
import SwiftUI
import TimeTrackerCore
import UniformTypeIdentifiers

/// Pick a date range (and optionally one project), then save a CSV.
struct ExportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var from: Date
    @State private var to: Date
    /// nil = all projects.
    @State private var projectID: UUID?
    /// Set by a preset (or the period the window was showing) so ranges like
    /// "Friday 17:00 to Friday 17:00" export exactly; cleared on manual edits.
    @State private var exactRange: DateInterval?
    private let initialRange: DateInterval
    @State private var errorMessage: String?
    @WeekSettingsStorage private var weekSettings

    init(initialRange: DateInterval, projectID: UUID? = nil) {
        _from = State(initialValue: initialRange.start)
        _to = State(initialValue: initialRange.end.addingTimeInterval(-1))
        _projectID = State(initialValue: projectID)
        self.initialRange = initialRange
    }

    /// Day boundaries follow the work time zone from Settings.
    private var calendar: Calendar { weekSettings.calendar }

    /// From the start of `from` to the end of `to` (both days included), in the
    /// work time zone. A week preset uses the exact week boundaries instead.
    private var range: DateInterval {
        if let exactRange { return exactRange }
        let start = calendar.startOfDay(for: from)
        let lastDay = calendar.startOfDay(for: max(from, to))
        let end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        return DateInterval(start: start, end: end)
    }

    private var selectedEntries: [TimeEntry] {
        let all = Reports.entries(model.entries, overlapping: range, now: model.now)
        guard let projectID else { return all }
        return all.filter { $0.projectID == projectID }
    }

    /// Projects that have time in the range, plus active ones.
    private var projectChoices: [Project] {
        var list = model.projects
        let ids = Set(list.map(\.id))
        for id in Set(Reports.entries(model.entries, overlapping: range, now: model.now).map(\.projectID))
        where !ids.contains(id) {
            if let p = model.project(id: id) { list.append(p) }
        }
        return list
    }

    var body: some View {
        let entries = selectedEntries
        let total = Reports.totals(entries, in: range, now: model.now).values.reduce(0, +)

        VStack(alignment: .leading, spacing: 16) {
            Text("Export CSV").font(.headline)

            HStack(spacing: 6) {
                Button("This Week") { setWeek(offset: 0) }
                Button("Last Week") { setWeek(offset: -1) }
                Button("This Month") { setMonth(offset: 0) }
                Button("Last Month") { setMonth(offset: -1) }
            }
            .controlSize(.small)

            Form {
                DatePicker("From", selection: $from, displayedComponents: .date)
                DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                Picker("Project", selection: $projectID) {
                    Text("All projects").tag(UUID?.none)
                    Divider()
                    ForEach(projectChoices) { p in
                        Text(p.isDeleted ? "\(p.name) (removed)" : p.name).tag(UUID?.some(p.id))
                    }
                }
            }

            Text("\(entries.count) \(entries.count == 1 ? "entry" : "entries"), \(DurationFormat.short(total)) total")
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if let other = weekSettings.otherTimeZone {
                Text("Times are exported in both \(TimeZone.current.identifier) (this Mac) and \(other.identifier) (work).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save…") { save(entries) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(entries.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onChange(of: from) { newFrom in
            if to < newFrom { to = newFrom }
            if let exactRange, newFrom != exactRange.start { self.exactRange = nil }
        }
        .onChange(of: to) { newTo in
            if let exactRange, newTo != exactRange.end.addingTimeInterval(-1) { self.exactRange = nil }
        }
        .onAppear {
            // The window passes its current period; keep its exact bounds
            // (a week may end at e.g. Friday 17:00).
            if exactRange == nil { exactRange = initialRange }
        }
    }

    private func setWeek(offset: Int) {
        let anchor = ReportPeriod.week.shift(Date(), by: offset, settings: weekSettings)
        setExact(ReportPeriod.week.interval(containing: anchor, settings: weekSettings))
    }

    private func setMonth(offset: Int) {
        let anchor = ReportPeriod.month.shift(Date(), by: offset, settings: weekSettings)
        setExact(ReportPeriod.month.interval(containing: anchor, settings: weekSettings))
    }

    private func setExact(_ interval: DateInterval) {
        from = interval.start
        to = interval.end.addingTimeInterval(-1)
        exactRange = interval
    }

    private func save(_ entries: [TimeEntry]) {
        let csv = CSVExport.csv(
            entries: entries,
            range: range,
            projectName: { model.project(id: $0)?.name ?? "Unknown project" },
            now: model.now,
            timeZone: .current,
            secondTimeZone: weekSettings.timeZone
        )

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedFileName()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            dismiss()
        } catch {
            errorMessage = "Couldn't save: \(error.localizedDescription)"
        }
    }

    private func suggestedFileName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let lastDay = range.end.addingTimeInterval(-1)
        var name = "Timesheet \(f.string(from: range.start)) to \(f.string(from: lastDay))"
        if let projectID, let p = model.project(id: projectID) {
            name += " - " + p.name.replacingOccurrences(of: "/", with: "-")
        }
        return name + ".csv"
    }
}
