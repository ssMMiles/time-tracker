import AppKit
import Foundation
import ServiceManagement
import TimeTrackerCore

/// The app-wide state SwiftUI views observe. Wraps `TimeStore` and republishes
/// its data after every change. Views call methods here, never the store directly.
@MainActor
final class AppModel: ObservableObject {
    let store: TimeStore

    @Published private(set) var data: TimeData
    /// Ticks every second so running timers update on screen.
    @Published private(set) var now = Date()

    /// Background sync with the Worker. Observe it separately (it's injected
    /// as its own environment object).
    private(set) var sync: SyncController!
    /// Starts/pauses the Hubstaff desktop app with our timer. Also injected
    /// as its own environment object.
    let hubstaff = HubstaffController()

    private var idleMonitor: IdleMonitor?
    private var ticker: Timer?

    init(store: TimeStore = TimeStore()) {
        self.store = store
        self.data = store.data
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        sync = SyncController(store: store) { [weak self] in self?.refresh() }
        idleMonitor = IdleMonitor(model: self)
        hubstaff.adopt(runningProjectID: store.runningEntry?.projectID)
    }

    // MARK: - Reading

    /// All projects, done ones included (for the Edit window).
    var projects: [Project] { store.projects }
    /// Projects not marked done (for the dropdown).
    var openProjects: [Project] { store.openProjects }
    var entries: [TimeEntry] { store.entries }
    var runningEntry: TimeEntry? { store.runningEntry }
    var runningProject: Project? { runningEntry.flatMap { store.project(id: $0.projectID) } }
    var selectedProject: Project? { store.selectedProject }
    var isSelectedRunning: Bool { store.isSelectedRunning }
    /// Time on the selected project since it was picked; ticks with `now`.
    var selectedSessionTotal: TimeInterval { store.selectedSessionTotal(now: now) }
    /// All-time total for a project; ticks with `now`.
    func totalTime(_ projectID: UUID) -> TimeInterval { store.totalTime(projectID: projectID, now: now) }
    func project(id: UUID) -> Project? { store.project(id: id) }
    /// All-time earnings for a project with an hourly rate, formatted in its
    /// currency (e.g. "£123.45"); nil without a rate. Ticks with `now`.
    func earningsText(_ projectID: UUID) -> String? {
        guard let p = store.project(id: projectID),
              let amount = p.earnings(for: totalTime(projectID)) else { return nil }
        return MoneyFormat.string(amount, currencyCode: p.currencyCode)
    }

    // MARK: - Changing (each call saves and republishes)

    func select(_ projectID: UUID) { change { $0.select(projectID: projectID) } }
    func startSelected() { change { $0.startSelected() } }
    func pause() { change { $0.pause() } }
    func finish() { change { $0.finish() } }
    func toggle(_ projectID: UUID) { change { $0.toggle(projectID: projectID) } }
    func start(_ projectID: UUID) { change { $0.start(projectID: projectID) } }
    func stop() { change { $0.stop() } }
    @discardableResult
    func addProject(name: String, description: String? = nil) -> Project? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var created: Project?
        change { created = $0.addProject(name: trimmed, description: description) }
        return created
    }
    func renameProject(_ id: UUID, to name: String) { change { $0.renameProject(id: id, to: name) } }
    func updateProject(_ id: UUID, name: String, description: String?) {
        change { $0.updateProject(id: id, name: name, description: description) }
    }
    func setProjectColor(_ id: UUID, hex: String?) { change { $0.setProjectColor(id: id, colorHex: hex) } }
    func setProjectRate(_ id: UUID, hourlyRate: Double?, currencyCode: String?) {
        change { $0.setProjectRate(id: id, hourlyRate: hourlyRate, currencyCode: currencyCode) }
    }
    func setProjectDone(_ id: UUID, _ done: Bool) { change { $0.setProjectDone(id: id, done) } }
    func setProjectDescription(_ id: UUID, to description: String?) {
        change { $0.setProjectDescription(id: id, to: description) }
    }
    func addMinutes(_ minutes: Double, projectID: UUID, note: String? = nil) {
        change { $0.addMinutes(minutes, projectID: projectID, note: note) }
    }
    func removeProject(_ id: UUID) { change { $0.removeProject(id: id) } }
    func addEntry(projectID: UUID, start: Date, end: Date, note: String?) {
        change { $0.addEntry(projectID: projectID, start: start, end: end, note: note) }
    }
    func updateEntry(_ entry: TimeEntry) { change { $0.updateEntry(entry) } }
    func deleteEntry(_ id: UUID) { change { $0.deleteEntry(id: id) } }

    /// Runs any store mutation (also used by the sync layer) and republishes.
    func change(_ body: (TimeStore) -> Void) {
        body(store)
        refresh()
        sync?.scheduleSync()
        followWithHubstaff()
    }

    // MARK: - Hubstaff

    /// Links one of our projects to a Hubstaff project (nil unlinks). If it's
    /// running, Hubstaff starts or stops right away to match.
    func setHubstaffLink(_ hubstaffID: Int?, for projectID: UUID) {
        hubstaff.setLink(hubstaffID, for: projectID)
        followWithHubstaff()
    }

    func setHubstaffEnabled(_ on: Bool) {
        hubstaff.isEnabled = on
        followWithHubstaff()
    }

    private func followWithHubstaff() {
        hubstaff.follow(runningProjectID: store.runningEntry?.projectID)
    }

    /// Republish after the store changed underneath us (e.g. after a sync).
    func refresh() {
        data = store.data
        now = Date()
    }

    // MARK: - Launch at login

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("TimeTracker: launch at login change failed: \(error)")
        }
        objectWillChange.send()
    }
}

enum DurationFormat {
    /// "1:05:09" for running timers.
    static func clock(_ interval: TimeInterval) -> String {
        let s = Int(interval)
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// "3h 05m" for totals.
    static func short(_ interval: TimeInterval) -> String {
        let m = Int(interval) / 60
        return m >= 60 ? String(format: "%dh %02dm", m / 60, m % 60) : "\(m)m"
    }
}

enum MoneyFormat {
    private static var formatters: [String: NumberFormatter] = [:]

    /// This Mac's currency, used when a project doesn't name one.
    static var localCurrencyCode: String { Locale.current.currency?.identifier ?? "USD" }

    /// "$1,234.56" in the given ISO 4217 currency (this Mac's when nil).
    static func string(_ amount: Double, currencyCode: String?) -> String {
        let code = currencyCode ?? localCurrencyCode
        let f: NumberFormatter
        if let cached = formatters[code] {
            f = cached
        } else {
            f = NumberFormatter()
            f.numberStyle = .currency
            f.currencyCode = code
            f.minimumFractionDigits = 2
            f.maximumFractionDigits = 2
            formatters[code] = f
        }
        return f.string(from: NSNumber(value: amount)) ?? String(format: "%.2f %@", amount, code)
    }

    /// Currency codes for the picker, most common first.
    static var pickerCodes: [String] {
        let common = [localCurrencyCode, "USD", "EUR", "GBP", "AUD", "CAD", "NZD", "CHF", "JPY"]
        var seen = Set<String>()
        let rest = Locale.Currency.isoCurrencies.map(\.identifier).sorted()
        return (common + rest).filter { seen.insert($0).inserted }
    }
}
