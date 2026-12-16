import AppKit
import Foundation
import TimeTrackerCore

/// Starts and pauses the Hubstaff desktop app's timer along with ours, using
/// the `HubstaffCLI` tool inside Hubstaff.app ("scripted control", a Hubstaff
/// beta). The first command makes Hubstaff ask for permission: choose
/// "Always allow".
///
/// Links from our projects to Hubstaff projects are kept per Mac in
/// UserDefaults (never synced): Hubstaff runs on each Mac separately.
/// Only local actions drive Hubstaff. A timer started on another device and
/// pulled in by sync doesn't start Hubstaff here.
@MainActor
final class HubstaffController: ObservableObject {
    /// Hubstaff projects from the last `HubstaffCLI projects` run.
    @Published private(set) var projects: [HubstaffProject] = []
    @Published private(set) var isLoadingProjects = false
    /// The last command's failure, shown in Settings; cleared on success.
    @Published private(set) var lastError: String?
    @Published private(set) var status: HubstaffStatus?
    /// Our project id (uuidString) → Hubstaff project id.
    @Published private(set) var links: [String: Int]

    private static let enabledKey = "hubstaffEnabled"
    private static let linksKey = "hubstaffLinks"

    private var reconciler = HubstaffReconciler()
    /// Runs CLI commands one at a time, in order, off the main thread.
    private let queue = DispatchQueue(label: "TimeTracker.Hubstaff")

    init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.linksKey) ?? [:]
        links = stored.compactMapValues { ($0 as? NSNumber)?.intValue }
    }

    // MARK: - Settings

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            objectWillChange.send()
        }
    }

    /// The CLI inside Hubstaff.app, if Hubstaff is installed.
    var cliURL: URL? {
        var apps: [URL] = []
        for id in ["com.netsoft.Hubstaff", "com.hubstaff.Hubstaff", "com.netsoft.hubstaff"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { apps.append(url) }
        }
        apps.append(URL(fileURLWithPath: "/Applications/Hubstaff.app"))
        apps.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Hubstaff.app"))
        return apps
            .map { $0.appendingPathComponent("Contents/MacOS/HubstaffCLI") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func link(for projectID: UUID) -> Int? { links[projectID.uuidString] }

    func project(id: Int) -> HubstaffProject? { projects.first { $0.id == id } }

    /// Links (or with nil, unlinks) one of our projects to a Hubstaff project.
    func setLink(_ hubstaffID: Int?, for projectID: UUID) {
        links[projectID.uuidString] = hubstaffID
        UserDefaults.standard.set(links, forKey: Self.linksKey)
    }

    // MARK: - Following our timer

    /// Remembers what's running at launch without touching Hubstaff, so
    /// opening the app never starts or stops it.
    func adopt(runningProjectID: UUID?) {
        reconciler = HubstaffReconciler(applied: desired(for: runningProjectID))
    }

    /// Call after every local change: starts, switches or stops Hubstaff if
    /// the linked project that should be tracking changed.
    func follow(runningProjectID: UUID?) {
        guard let command = reconciler.command(for: desired(for: runningProjectID)) else { return }
        switch command {
        case .start(let id):
            run(["start_project", String(id)], launch: true) { _ in }
        case .stop:
            run(["stop"]) { _ in }
        }
    }

    private func desired(for runningProjectID: UUID?) -> Int? {
        guard isEnabled, let id = runningProjectID else { return nil }
        return link(for: id)
    }

    // MARK: - Reading Hubstaff

    func loadProjects() {
        guard !isLoadingProjects else { return }
        isLoadingProjects = true
        run(["projects"], launch: true) { [weak self] output in
            guard let self else { return }
            self.isLoadingProjects = false
            guard let output else { return }
            let parsed = HubstaffOutput.projects(from: output)
            if parsed.isEmpty {
                self.lastError = "Hubstaff listed no projects. Output: \(output.prefix(200))"
            } else {
                self.projects = parsed.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
            }
        }
    }

    func refreshStatus() {
        run(["status"]) { [weak self] output in
            self?.status = output.flatMap(HubstaffOutput.status(from:))
        }
    }

    // MARK: - Running the CLI

    /// Runs HubstaffCLI with `arguments`; `done` gets stdout on success, or
    /// nil after a failure (recorded in `lastError`). With `launch`, starts
    /// Hubstaff first (hidden) if it isn't running. Hubstaff tends to bring
    /// itself to the front when scripted, so focus goes back to whatever app
    /// you were in once the command finishes.
    private func run(_ arguments: [String], launch: Bool = false, done: @escaping @MainActor (String?) -> Void) {
        guard let cli = cliURL else {
            lastError = "Hubstaff isn't installed in Applications."
            done(nil)
            return
        }
        let appURL = cli.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let wasRunning = hubstaffApp(at: appURL)
        let wasVisible = wasRunning.map { !$0.isHidden } ?? false
        let previous = NSWorkspace.shared.frontmostApplication.flatMap { isHubstaff($0, appURL) ? nil : $0 }
        guardFocus(start: previous, appURL: appURL, hideAfter: !wasVisible)

        let go = { [weak self] in
            guard let self else { return }
            self.queue.async {
                let result = Self.execute(cli, arguments)
                Task { @MainActor [weak self] in
                    self?.restoreFocus()
                    switch result {
                    case .success(let output):
                        self?.lastError = nil
                        done(output)
                    case .failure(let message):
                        NSLog("TimeTracker: HubstaffCLI \(arguments.joined(separator: " ")) failed: \(message)")
                        self?.lastError = message
                        done(nil)
                    }
                }
            }
        }
        if launch && wasRunning == nil {
            launchHidden(appURL) { go() }
        } else {
            go()
        }
    }

    // MARK: - Keeping Hubstaff out of the way

    private func hubstaffApp(at appURL: URL) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { isHubstaff($0, appURL) }
    }

    private func isHubstaff(_ app: NSRunningApplication, _ appURL: URL) -> Bool {
        app.bundleURL?.standardizedFileURL == appURL.standardizedFileURL
    }

    /// Opens Hubstaff without activating it, then waits (up to 20 s) for it
    /// to get going before `then`.
    private func launchHidden(_ appURL: URL, then: @escaping @MainActor () -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            Task { @MainActor in
                if let error { NSLog("TimeTracker: launching Hubstaff failed: \(error)") }
                // Give it time to sign in and open its scripting socket.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                then()
            }
        }
    }

    /// The app to return focus to, while commands are running.
    private var focusReturnApp: NSRunningApplication?
    private var focusAppURL: URL?
    private var hideHubstaffAfter = false
    private var commandsInFlight = 0
    /// Keep bouncing focus back for a moment after the last command, since
    /// Hubstaff can activate a beat late.
    private var guardUntil = Date.distantPast
    private var activationObserver: NSObjectProtocol?

    private func guardFocus(start previous: NSRunningApplication?, appURL: URL, hideAfter: Bool) {
        if commandsInFlight == 0 || focusReturnApp == nil {
            focusReturnApp = previous
            hideHubstaffAfter = hideAfter
        }
        focusAppURL = appURL
        commandsInFlight += 1
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                Task { @MainActor in self?.didActivate(app) }
            }
        }
    }

    private func restoreFocus() {
        commandsInFlight = max(0, commandsInFlight - 1)
        guard commandsInFlight == 0 else { return }
        guardUntil = Date().addingTimeInterval(3)
        if let url = focusAppURL, let front = NSWorkspace.shared.frontmostApplication, isHubstaff(front, url) {
            sendFocusBack()
        }
    }

    /// While a command runs Hubstaff may show its scripted-control permission
    /// prompt, so leave it in front until the command finishes; after that,
    /// any activation in the grace period is bounced straight back.
    private func didActivate(_ app: NSRunningApplication?) {
        guard let app, let url = focusAppURL, isHubstaff(app, url),
              commandsInFlight == 0, Date() < guardUntil else { return }
        sendFocusBack()
    }

    private func sendFocusBack() {
        guard let url = focusAppURL else { return }
        if hideHubstaffAfter { hubstaffApp(at: url)?.hide() }
        if let previous = focusReturnApp, !previous.isTerminated {
            if #available(macOS 14, *) { previous.activate() } else { previous.activate(options: []) }
        }
    }

    private enum CLIResult { case success(String), failure(String) }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private nonisolated static func execute(_ cli: URL, _ arguments: [String]) -> CLIResult {
        let process = Process()
        process.executableURL = cli
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .failure(error.localizedDescription) }

        // Drain both pipes while it runs so a full pipe can't block it.
        let outData = Buffer(), errData = Buffer()
        let reads = DispatchGroup()
        DispatchQueue.global().async(group: reads) { outData.data = out.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: reads) { errData.data = err.fileHandleForReading.readDataToEndOfFile() }

        // The first run shows Hubstaff's permission prompt, so allow a while.
        if exited.wait(timeout: .now() + 60) == .timedOut {
            process.terminate()
            return .failure("Hubstaff didn't answer. Is it running, and is scripted control allowed in its preferences?")
        }
        _ = reads.wait(timeout: .now() + 5)
        let stdout = String(decoding: outData.data, as: UTF8.self)
        let stderr = String(decoding: errData.data, as: UTF8.self)
        if process.terminationStatus != 0 {
            let message = [stderr, stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "exit code \(process.terminationStatus)"
            return .failure(message)
        }
        return .success(stdout)
    }
}
