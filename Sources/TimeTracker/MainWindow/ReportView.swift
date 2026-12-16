import SwiftUI
import TimeTrackerCore

/// Right-hand side of the Edit window: one project (or all of them) over a
/// day, week or month. Shows the total, a breakdown, and every entry, which
/// can be edited (double-click) or removed (right-click, or select + Delete).
struct ReportView: View {
    @EnvironmentObject private var model: AppModel

    /// nil = all projects.
    let projectID: UUID?
    @Binding var period: ReportPeriod
    @Binding var anchor: Date
    var onEditProject: (Project) -> Void
    var onRemoveProject: (Project) -> Void
    var onAddProject: () -> Void

    @State private var selection = Set<UUID>()
    @State private var editing: EntryDraft?
    @State private var pendingDelete: Set<UUID> = []
    @WeekSettingsStorage private var weekSettings

    private var project: Project? { projectID.flatMap { model.project(id: $0) } }
    private var interval: DateInterval { period.interval(containing: anchor, settings: weekSettings) }

    /// Entries for the scope (one project or all), not limited to the period.
    private var scopedEntries: [TimeEntry] {
        guard let projectID else { return model.entries }
        return model.entries.filter { $0.projectID == projectID }
    }

    var body: some View {
        if model.projects.isEmpty && projectID == nil && model.entries.isEmpty {
            VStack(spacing: 10) {
                Text("No projects yet").font(.title3.weight(.semibold))
                Text("Create a project to start tracking time.").foregroundStyle(.secondary)
                Button("New Project…", action: onAddProject).controlSize(.large)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content
        }
    }

    private var content: some View {
        let entries = scopedEntries
        let interval = interval
        let periodEntries = Reports.entries(entries, overlapping: interval, now: model.now)
        let total = Reports.totals(entries, in: interval, now: model.now).values.reduce(0, +)
        let subdivisions = period.subdivisions(of: interval, settings: weekSettings)
        let style = weekSettings.dateStyle

        return VStack(alignment: .leading, spacing: 0) {
            header(total: total)
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)

            List(selection: $selection) {
                if projectID == nil {
                    let byProject = Reports.totals(entries, in: interval, now: model.now)
                    if !byProject.isEmpty {
                        Section("By project") {
                            ForEach(byProject.sorted { $0.value > $1.value }, id: \.key) { id, seconds in
                                let p = model.project(id: id)
                                BreakdownRow(seconds: seconds, max: byProject.values.max() ?? 1,
                                             color: p?.color ?? .gray) {
                                    HStack(spacing: 6) {
                                        ProjectDot(project: p)
                                        Text(p?.name ?? "Unknown project")
                                        ProjectBadges(project: p)
                                    }
                                }
                            }
                        }
                    }
                }

                if !subdivisions.isEmpty {
                    let totals = subdivisions.map { Reports.totals(entries, in: $0, now: model.now).values.reduce(0, +) }
                    let maxTotal = totals.max() ?? 0
                    Section(period == .week ? "By day" : "By week") {
                        ForEach(Array(subdivisions.enumerated()), id: \.offset) { i, sub in
                            BreakdownRow(seconds: totals[i], max: maxTotal,
                                         color: project?.color ?? .accentColor) {
                                Text(subdivisionLabel(sub))
                                    .foregroundStyle(sub.contains(Date()) ? Color.accentColor : .primary)
                            }
                        }
                    }
                }

                if periodEntries.isEmpty {
                    Section("Entries") {
                        Text("No time logged in this \(period.rawValue). Use Add Time to log some by hand.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    // Calendar days in the work time zone, clipped to the period
                    // (a week ending Friday 17:00 starts and ends mid-day).
                    let days = Reports.days(in: interval, calendar: weekSettings.calendar)
                        .compactMap { $0.intersection(with: interval) }
                        .filter { $0.duration > 0 }
                    ForEach(days.reversed(), id: \.start) { day in
                        // An entry is listed under the day it started (or the
                        // first day on screen, if it started before).
                        let dayEntries = periodEntries.filter {
                            day.contains(max($0.start, interval.start))
                        }
                        if !dayEntries.isEmpty {
                            Section {
                                ForEach(dayEntries) { entry in
                                    EntryRow(entry: entry, showProject: projectID == nil,
                                             workTimeZone: weekSettings.otherTimeZone).tag(entry.id)
                                }
                            } header: {
                                HStack {
                                    Text(day.start, format: style.weekday(.wide).day().month(.wide))
                                    Spacer()
                                    Text(DurationFormat.short(
                                        Reports.totals(entries, in: day, now: model.now).values.reduce(0, +)
                                    ))
                                    .monospacedDigit()
                                }
                            }
                        }
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                let entryIDs = ids.filter { id in periodEntries.contains { $0.id == id } }
                if entryIDs.count == 1, let id = entryIDs.first {
                    Button("Edit Entry…") { edit(id) }
                }
                if !entryIDs.isEmpty {
                    Button(entryIDs.count == 1 ? "Remove Entry…" : "Remove \(entryIDs.count) Entries…",
                           role: .destructive) {
                        pendingDelete = entryIDs
                    }
                }
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first { edit(id) }
            }
            .onDeleteCommand {
                let ids = selection.filter { id in periodEntries.contains { $0.id == id } }
                if !ids.isEmpty { pendingDelete = ids }
            }
        }
        .sheet(item: $editing) { draft in
            EntryEditor(draft: draft)
        }
        .confirmationDialog(
            pendingDelete.count == 1 ? "Remove this entry?" : "Remove \(pendingDelete.count) entries?",
            isPresented: Binding(get: { !pendingDelete.isEmpty }, set: { if !$0 { pendingDelete = [] } })
        ) {
            Button("Remove", role: .destructive) {
                for id in pendingDelete { model.deleteEntry(id) }
                selection.subtract(pendingDelete)
                pendingDelete = []
            }
        } message: {
            Text("The time is taken out of your totals and exports.")
        }
        .onChange(of: projectID) { _ in selection = [] }
    }

    // MARK: - Header

    private func header(total: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let project {
                    ProjectDot(project: project)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(project.name).font(.title2.weight(.semibold))
                            ProjectBadges(project: project)
                        }
                        Text("\(DurationFormat.short(model.totalTime(project.id))) all time")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        if let description = project.description, !description.isEmpty {
                            Text(description).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer()
                    if !project.isDeleted {
                        Button("Edit…") { onEditProject(project) }
                        Button(project.isDone ? "Reopen" : "Mark as Done") {
                            model.setProjectDone(project.id, !project.isDone)
                        }
                        .help(project.isDone ? "Show it in the menu bar again"
                                                  : "Hide it from the menu bar; it stays here")
                        Button("Remove…", role: .destructive) { onRemoveProject(project) }
                    }
                } else {
                    Text("All Projects").font(.title2.weight(.semibold))
                    Spacer()
                }
            }

            HStack(spacing: 10) {
                Picker("Period", selection: $period) {
                    Text("Day").tag(ReportPeriod.day)
                    Text("Week").tag(ReportPeriod.week)
                    Text("Month").tag(ReportPeriod.month)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)

                Button { anchor = period.shift(anchor, by: -1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous \(period.rawValue)")
                Button { anchor = period.shift(anchor, by: 1) } label: { Image(systemName: "chevron.right") }
                    .help("Next \(period.rawValue)")
                Button("Today") { anchor = Date() }
                    .disabled(interval.contains(Date()))

                Text(periodLabel).font(.headline).monospacedDigit()

                Spacer()

                Text(DurationFormat.short(total))
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .help("Total for this \(period.rawValue)")
            }
        }
    }

    private var periodLabel: String {
        let interval = interval
        let style = weekSettings.dateStyle
        switch period {
        case .day:
            return interval.start.formatted(style.weekday(.wide).day().month(.wide).year())
        case .week:
            return rangeLabel(interval)
        case .month:
            return interval.start.formatted(style.month(.wide).year())
        }
    }

    private func subdivisionLabel(_ sub: DateInterval) -> String {
        switch period {
        case .week:
            return sub.start.formatted(weekSettings.dateStyle.weekday(.wide).day())
        default:
            return rangeLabel(sub)
        }
    }

    /// "14 – 20 Dec 2026" (`end` is exclusive, so show the moment before), in
    /// the work time zone. Adds times when the week doesn't end at midnight.
    private func rangeLabel(_ interval: DateInterval) -> String {
        let f = DateIntervalFormatter()
        f.timeZone = weekSettings.timeZone
        f.dateStyle = .medium
        let cal = weekSettings.calendar
        let midnightAligned = cal.startOfDay(for: interval.start) == interval.start
            && cal.startOfDay(for: interval.end) == interval.end
        f.timeStyle = midnightAligned ? .none : .short
        let end = midnightAligned ? interval.end.addingTimeInterval(-1) : interval.end
        return f.string(from: interval.start, to: end)
    }

    private func edit(_ id: UUID) {
        guard let entry = model.entries.first(where: { $0.id == id }) else { return }
        editing = EntryDraft(entry: entry)
    }
}

/// "Done" / "Removed" tags next to a project name.
struct ProjectBadges: View {
    let project: Project?
    var body: some View {
        if let project, project.isDeleted {
            Badge(text: "Removed")
        } else if let project, project.isDone {
            Badge(text: "Done")
        }
    }
}

private struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
            .foregroundStyle(.secondary)
    }
}

/// Label, proportional bar, duration.
private struct BreakdownRow<Label: View>: View {
    let seconds: TimeInterval
    let max: TimeInterval
    let color: Color
    @ViewBuilder var label: () -> Label

    var body: some View {
        HStack(spacing: 12) {
            label().frame(width: 200, alignment: .leading)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.opacity(seconds > 0 ? 0.75 : 0))
                    .frame(width: max > 0 ? geo.size.width * seconds / max : 0)
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)
            Text(seconds >= 60 ? DurationFormat.short(seconds) : "–")
                .monospacedDigit()
                .foregroundStyle(seconds >= 60 ? .primary : .tertiary)
                .frame(minWidth: 64, alignment: .trailing)
        }
    }
}

private struct EntryRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: TimeEntry
    let showProject: Bool
    /// Set when the work time zone differs from the Mac's: times show in both.
    let workTimeZone: TimeZone?

    var body: some View {
        let project = model.project(id: entry.projectID)
        HStack(spacing: 10) {
            if showProject { ProjectDot(project: project) }
            VStack(alignment: .leading, spacing: 2) {
                if showProject {
                    Text(project?.name ?? "Unknown project")
                }
                if let note = entry.note, !note.isEmpty {
                    Text(note)
                        .font(showProject ? .caption : .body)
                        .foregroundStyle(showProject ? .secondary : .primary)
                        .lineLimit(1)
                } else if !showProject {
                    Text("No note").foregroundStyle(.tertiary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(timeRange(in: .current))
                if let workTimeZone {
                    Text("\(timeRange(in: workTimeZone)) \(workTimeZone.abbreviation(for: entry.start) ?? workTimeZone.identifier)")
                        .font(.caption)
                        .help("In your work time zone, \(workTimeZone.identifier)")
                }
            }
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Text(entry.isRunning ? DurationFormat.clock(entry.duration(now: model.now))
                                 : DurationFormat.short(entry.duration(now: model.now)))
                .monospacedDigit()
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }

    private func timeRange(in tz: TimeZone) -> String {
        var style = Date.FormatStyle().hour().minute()
        style.timeZone = tz
        let start = entry.start.formatted(style)
        guard let end = entry.end else { return "\(start) – now" }
        return "\(start) – \(end.formatted(style))"
    }
}
