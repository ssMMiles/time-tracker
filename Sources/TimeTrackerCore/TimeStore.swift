import Foundation

/// The local, offline-first store. Holds all data in memory and writes it to a
/// JSON file after every change. Not thread-safe: use it from the main thread.
public final class TimeStore {
    public private(set) var data: TimeData
    public let fileURL: URL
    private let clock: () -> Date

    /// ~/Library/Application Support/TimeTracker/data.json
    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("TimeTracker", isDirectory: true)
            .appendingPathComponent("data.json")
    }

    /// Loads from `fileURL`, or starts empty if the file doesn't exist yet.
    public init(fileURL: URL = TimeStore.defaultFileURL, clock: @escaping () -> Date = Date.init) {
        self.fileURL = fileURL
        // Whole milliseconds, matching the JSON date precision, so a record
        // survives a round trip through the sync server unchanged.
        self.clock = { Date(timeIntervalSince1970: (clock().timeIntervalSince1970 * 1000).rounded(.down) / 1000) }
        if let raw = try? Data(contentsOf: fileURL),
           let decoded = try? TimeJSON.decoder().decode(TimeData.self, from: raw) {
            self.data = decoded
        } else {
            self.data = TimeData()
        }
    }

    // MARK: - Reading

    /// Projects not deleted, oldest first.
    public var projects: [Project] {
        data.projects.filter { !$0.isDeleted }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Projects for the dropdown: not deleted and not done, oldest first.
    public var openProjects: [Project] { projects.filter { !$0.isDone } }

    /// Entries not deleted, newest first.
    public var entries: [TimeEntry] {
        data.entries.filter { !$0.isDeleted }.sorted { $0.start > $1.start }
    }

    public var runningEntry: TimeEntry? {
        data.entries.first { $0.isRunning && !$0.isDeleted }
    }

    /// Includes deleted projects, so old entries can still show a name.
    public func project(id: UUID) -> Project? {
        data.projects.first { $0.id == id }
    }

    // MARK: - Projects

    @discardableResult
    public func addProject(name: String, description: String? = nil, colorHex: String? = nil) -> Project {
        // Pick the next palette color so projects look different by default.
        let color = colorHex ?? Project.palette[data.projects.count % Project.palette.count]
        let p = Project(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        description: Self.clean(description),
                        colorHex: color, createdAt: clock())
        data.projects.append(p)
        persist()
        return p
    }

    public func renameProject(id: UUID, to name: String) {
        mutateProject(id) { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public func updateProject(id: UUID, name: String, description: String?) {
        mutateProject(id) {
            $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.description = Self.clean(description)
        }
    }

    public func setProjectDescription(id: UUID, to description: String?) {
        mutateProject(id) { $0.description = Self.clean(description) }
    }

    private static func clean(_ text: String?) -> String? {
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    public func setProjectColor(id: UUID, colorHex: String?) {
        mutateProject(id) { $0.colorHex = colorHex }
    }

    /// Sets the project's hourly rate and currency. A rate of nil, 0 or less
    /// clears it (and the currency). Currency codes are stored uppercased; blank means "this Mac's".
    public func setProjectRate(id: UUID, hourlyRate: Double?, currencyCode: String?) {
        let rate = hourlyRate.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        let code = rate == nil ? nil : Self.clean(currencyCode)?.uppercased()
        guard let p = project(id: id), p.hourlyRate != rate || p.currencyCode != code else { return }
        mutateProject(id) {
            $0.hourlyRate = rate
            $0.currencyCode = code
        }
    }

    /// Soft-deletes the project and stops its timer. Its entries are kept.
    public func removeProject(id: UUID) {
        if runningEntry?.projectID == id { stop(save: false) }
        if data.selectedProjectID == id { data.selectedProjectID = nil; data.selectedAt = nil }
        mutateProject(id) { $0.deletedAt = self.clock() }
    }

    // MARK: - Selection (the dropdown's flow)
    //
    // Pick a project (doesn't start it; pauses whatever was running), then
    // Start / Pause as often as you like, then Finish to stop and clear it.

    public var selectedProject: Project? {
        data.selectedProjectID.flatMap(project(id:)).flatMap { $0.isDeleted ? nil : $0 }
    }

    public var isSelectedRunning: Bool {
        guard let id = data.selectedProjectID else { return false }
        return runningEntry?.projectID == id
    }

    /// Selects a project without starting it. Pauses anything running.
    /// Re-selecting the current project changes nothing.
    public func select(projectID: UUID) {
        guard data.selectedProjectID != projectID,
              let p = project(id: projectID), !p.isDeleted else { return }
        stop(save: false)
        data.selectedProjectID = projectID
        data.selectedAt = clock()
        if p.isDone { mutateProject(projectID) { $0.doneAt = nil } } else { persist() }
    }

    /// Starts (or resumes) the selected project.
    public func startSelected() {
        guard let id = selectedProject?.id, !isSelectedRunning else { return }
        start(projectID: id)
    }

    /// Pauses the selected project, keeping it selected.
    public func pause() { stop() }

    /// Stops the timer, marks the selected project done (hiding it from the
    /// dropdown) and clears the selection.
    public func finish() {
        guard let id = data.selectedProjectID else { stop(); return }
        setProjectDone(id: id, true)
    }

    /// Marks a project done or reopens it. Marking done stops its timer and
    /// clears it from the selection.
    public func setProjectDone(id: UUID, _ done: Bool) {
        if done {
            if runningEntry?.projectID == id { stop(save: false) }
            if data.selectedProjectID == id { data.selectedProjectID = nil; data.selectedAt = nil }
        }
        mutateProject(id) { $0.doneAt = done ? ($0.doneAt ?? self.clock()) : nil }
    }

    /// Time on the selected project since it was selected (across pauses).
    public func selectedSessionTotal(now: Date = Date()) -> TimeInterval {
        guard let id = data.selectedProjectID, let since = data.selectedAt else { return 0 }
        let window = DateInterval(start: since, end: max(since, now))
        return data.entries
            .filter { $0.projectID == id && !$0.isDeleted }
            .reduce(0) { $0 + $1.duration(in: window, now: now) }
    }

    /// All-time total for a project (shown in the menu bar).
    public func totalTime(projectID: UUID, now: Date = Date()) -> TimeInterval {
        data.entries
            .filter { $0.projectID == projectID && !$0.isDeleted }
            .reduce(0) { $0 + $1.duration(now: now) }
    }

    // MARK: - Idle and sleep

    /// Ends the running entry at `date` instead of now (e.g. when the Mac went
    /// to sleep or idle). Returns the entry that was stopped.
    @discardableResult
    public func stopRunning(at date: Date) -> TimeEntry? {
        guard let i = data.entries.firstIndex(where: { $0.isRunning && !$0.isDeleted }) else { return nil }
        data.entries[i].end = max(data.entries[i].start, min(date, clock()))
        data.entries[i].updatedAt = clock()
        persist()
        return data.entries[i]
    }

    /// Cuts an idle period off an entry: it now ends at `idleStart`. If the
    /// entry was still running and `resume` is true, a new entry for the same
    /// project starts now, so tracking carries on without the idle gap.
    public func removeIdleTime(entryID: UUID, idleStart: Date, resume: Bool) {
        guard let i = data.entries.firstIndex(where: { $0.id == entryID }) else { return }
        let wasRunning = data.entries[i].isRunning
        let projectID = data.entries[i].projectID
        let now = clock()
        let currentEnd = data.entries[i].end ?? now
        guard idleStart < currentEnd else { return }
        data.entries[i].end = max(data.entries[i].start, idleStart)
        data.entries[i].updatedAt = now
        if wasRunning && resume {
            data.entries.append(TimeEntry(projectID: projectID, start: now, updatedAt: now))
        }
        persist()
    }

    // MARK: - Timer

    /// Starts tracking `projectID`, stopping whatever was running. Also makes it
    /// the selected project if it isn't already.
    public func start(projectID: UUID) {
        guard let p = project(id: projectID), !p.isDeleted else { return }
        stop(save: false)
        let now = clock()
        if data.selectedProjectID != projectID {
            data.selectedProjectID = projectID
            data.selectedAt = now
        }
        if p.isDone, let i = data.projects.firstIndex(where: { $0.id == projectID }) {
            data.projects[i].doneAt = nil
            data.projects[i].updatedAt = now
        }
        data.entries.append(TimeEntry(projectID: projectID, start: now, updatedAt: now))
        persist()
    }

    /// Stops the running entry, if any.
    public func stop() { stop(save: true) }

    /// Stops if `projectID` is running, otherwise switches to it.
    public func toggle(projectID: UUID) {
        if runningEntry?.projectID == projectID { stop() } else { start(projectID: projectID) }
    }

    private func stop(save: Bool) {
        let now = clock()
        var changed = false
        for i in data.entries.indices where data.entries[i].isRunning && !data.entries[i].isDeleted {
            data.entries[i].end = now
            data.entries[i].updatedAt = now
            changed = true
        }
        if changed && save { persist() }
    }

    // MARK: - Entries (for the main window)

    /// Logs `minutes` of manual time ending now (or at `endingAt`).
    @discardableResult
    public func addMinutes(_ minutes: Double, projectID: UUID, endingAt end: Date? = nil, note: String? = nil) -> TimeEntry {
        let endDate = end ?? clock()
        return addEntry(projectID: projectID, start: endDate.addingTimeInterval(-minutes * 60), end: endDate, note: note)
    }

    @discardableResult
    public func addEntry(projectID: UUID, start: Date, end: Date, note: String? = nil) -> TimeEntry {
        let e = TimeEntry(projectID: projectID, start: start, end: end, note: note, updatedAt: clock())
        data.entries.append(e)
        persist()
        return e
    }

    /// Replaces the entry with the same id (bumps `updatedAt`).
    public func updateEntry(_ entry: TimeEntry) {
        guard let i = data.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        var e = entry
        e.updatedAt = clock()
        data.entries[i] = e
        persist()
    }

    public func deleteEntry(id: UUID) {
        guard let i = data.entries.firstIndex(where: { $0.id == id }) else { return }
        let now = clock()
        data.entries[i].deletedAt = now
        data.entries[i].updatedAt = now
        persist()
    }

    // MARK: - Sync support

    /// Records changed after `date` (all records if nil), deleted ones included.
    public func changes(since date: Date?) -> (projects: [Project], entries: [TimeEntry]) {
        guard let date else { return (data.projects, data.entries) }
        return (data.projects.filter { $0.updatedAt > date },
                data.entries.filter { $0.updatedAt > date })
    }

    /// Merges records from another device: newest `updatedAt` wins per id.
    /// If this leaves more than one running entry, the newest start keeps running.
    public func merge(projects incomingProjects: [Project], entries incomingEntries: [TimeEntry]) {
        data.projects = Self.lastWriteWins(data.projects, incomingProjects)
        data.entries = Self.lastWriteWins(data.entries, incomingEntries)

        let running = data.entries.indices
            .filter { data.entries[$0].isRunning && !data.entries[$0].isDeleted }
            .sorted { data.entries[$0].start > data.entries[$1].start }
        if running.count > 1 {
            let keeper = data.entries[running[0]]
            let now = clock()
            for i in running.dropFirst() {
                data.entries[i].end = keeper.start
                data.entries[i].updatedAt = now
            }
        }
        persist()
    }

    public func setLastSyncedAt(_ date: Date?) {
        data.lastSyncedAt = date
        persist()
    }

    public func setSyncCursor(_ cursor: String?) {
        data.syncCursor = cursor
        persist()
    }

    /// Forget sync progress so the next sync pushes and pulls everything.
    public func resetSyncState() {
        data.syncCursor = nil
        data.lastSyncedAt = nil
        persist()
    }

    private static func lastWriteWins<T: Identifiable>(_ local: [T], _ incoming: [T]) -> [T]
    where T.ID == UUID, T: SyncRecord {
        var byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt >= b.updatedAt ? a : b })
        for r in incoming {
            if let existing = byID[r.id], existing.updatedAt >= r.updatedAt { continue }
            byID[r.id] = r
        }
        // Keep local order stable, append new ones at the end.
        var seen = Set<UUID>()
        var result: [T] = []
        for r in local + incoming where !seen.contains(r.id) {
            seen.insert(r.id)
            if let winner = byID[r.id] { result.append(winner) }
        }
        return result
    }

    // MARK: - Persistence

    private func mutateProject(_ id: UUID, _ change: (inout Project) -> Void) {
        guard let i = data.projects.firstIndex(where: { $0.id == id }) else { return }
        change(&data.projects[i])
        data.projects[i].updatedAt = clock()
        persist()
    }

    private func persist() {
        do { try save() } catch { NSLog("TimeTracker: failed to save data: \(error)") }
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let raw = try TimeJSON.encoder().encode(data)
        try raw.write(to: fileURL, options: .atomic)
    }
}

/// Anything that merges by `updatedAt`.
public protocol SyncRecord { var updatedAt: Date { get } }
extension Project: SyncRecord {}
extension TimeEntry: SyncRecord {}
