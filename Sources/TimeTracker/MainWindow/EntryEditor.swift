import SwiftUI
import TimeTrackerCore

/// Editable copy of an entry (or a new one) for `EntryEditor`.
struct EntryDraft: Identifiable {
    enum Mode: Hashable { case minutes, range }

    let id: UUID
    /// nil when adding a new entry.
    var original: TimeEntry?
    var projectID: UUID
    var start: Date
    var end: Date
    var note: String
    /// New entries only: log a number of minutes, or a start/end range.
    var mode: Mode = .minutes
    var minutes: Int = 60

    var isRunning: Bool { original?.isRunning == true }

    init(entry: TimeEntry) {
        id = entry.id
        original = entry
        projectID = entry.projectID
        start = entry.start
        end = entry.end ?? Date()
        note = entry.note ?? ""
        mode = .range
    }

    /// A new entry ending now (if `day` is today) or at 17:00 on `day`.
    static func new(projectID: UUID?, day: Date) -> EntryDraft? {
        guard let projectID else { return nil }
        let cal = Calendar.current
        let end = cal.isDateInToday(day)
            ? Date()
            : cal.date(bySettingHour: 17, minute: 0, second: 0, of: day) ?? day
        return EntryDraft(projectID: projectID, start: end.addingTimeInterval(-3600), end: end)
    }

    private init(projectID: UUID, start: Date, end: Date) {
        self.id = UUID()
        self.original = nil
        self.projectID = projectID
        self.start = start
        self.end = end
        self.note = ""
    }
}

/// Sheet for adding time by hand (minutes, or a time range) or editing an
/// entry. A running entry's end can't be edited (pause it first); its start,
/// project and note can.
struct EntryEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State var draft: EntryDraft

    private var isNew: Bool { draft.original == nil }
    private var usesMinutes: Bool { isNew && draft.mode == .minutes }

    /// The start/end that will be saved.
    private var resolved: (start: Date, end: Date) {
        usesMinutes
            ? (draft.end.addingTimeInterval(-Double(draft.minutes) * 60), draft.end)
            : (draft.start, draft.end)
    }

    private var validationMessage: String? {
        if draft.isRunning {
            return draft.start <= Date() ? nil : "Start can't be in the future while the timer is running."
        }
        if usesMinutes && draft.minutes <= 0 { return "Enter how many minutes to log." }
        let (start, end) = resolved
        if end <= start { return "End must be after start." }
        if end.timeIntervalSince(start) > 24 * 3600 { return "One entry can be at most 24 hours." }
        return nil
    }

    /// Active projects, plus this entry's project if it's done or removed.
    private var projectChoices: [Project] {
        var list = model.projects
        if !list.contains(where: { $0.id == draft.projectID }), let p = model.project(id: draft.projectID) {
            list.append(p)
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add Time" : "Edit Entry").font(.headline)

            if isNew {
                Picker("Add as", selection: $draft.mode) {
                    Text("Minutes").tag(EntryDraft.Mode.minutes)
                    Text("Time range").tag(EntryDraft.Mode.range)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Form {
                Picker("Project", selection: $draft.projectID) {
                    ForEach(projectChoices) { p in
                        Text(p.isDeleted ? "\(p.name) (removed)" : p.isDone ? "\(p.name) (done)" : p.name)
                            .tag(p.id)
                    }
                }

                if usesMinutes {
                    LabeledContent("Minutes") {
                        HStack {
                            TextField("Minutes", value: $draft.minutes, format: .number)
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 80)
                            Stepper("Minutes", value: $draft.minutes, in: 0...1440, step: 15)
                                .labelsHidden()
                            Text(DurationFormat.short(Double(max(0, draft.minutes)) * 60))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    DatePicker("Ending at", selection: $draft.end)
                } else {
                    DatePicker("Start", selection: $draft.start)
                    if draft.isRunning {
                        LabeledContent("End") { Text("Running").foregroundStyle(.secondary) }
                    } else {
                        DatePicker("End", selection: $draft.end)
                        LabeledContent("Duration") {
                            Text(DurationFormat.short(max(0, draft.end.timeIntervalSince(draft.start))))
                                .monospacedDigit()
                        }
                    }
                }
                TextField("Note", text: $draft.note, prompt: Text("Optional"))
            }

            if let message = validationMessage {
                Text(message).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func save() {
        let trimmed = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = trimmed.isEmpty ? nil : trimmed
        if let original = draft.original {
            // Start from the current copy: the timer may have been paused from
            // the menu bar while this sheet was open. If the entry was removed
            // meanwhile, don't bring it back.
            guard var entry = model.entries.first(where: { $0.id == original.id }) else { dismiss(); return }
            entry.projectID = draft.projectID
            entry.start = draft.start
            if !draft.isRunning { entry.end = draft.end }
            if let end = entry.end, end <= entry.start { entry.end = entry.start }
            entry.note = note
            model.updateEntry(entry)
        } else {
            let (start, end) = resolved
            model.addEntry(projectID: draft.projectID, start: start, end: end, note: note)
        }
        dismiss()
    }
}
