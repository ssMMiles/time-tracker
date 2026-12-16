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
            run(["start_project", String(id), "--autostart"]) { [weak self] _ in self?.refreshStatus() }
        case .stop:
            run(["stop"]) { [weak self] _ in self?.refreshStatus() }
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
        run(["projects", "--autostart"]) { [weak self] output in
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
    /// nil after a failure (recorded in `lastError`).
    private func run(_ arguments: [String], done: @escaping @MainActor (String?) -> Void) {
        guard let cli = cliURL else {
            lastError = "Hubstaff isn't installed in Applications."
            done(nil)
            return
        }
        queue.async {
            let result = Self.execute(cli, arguments)
            Task { @MainActor [weak self] in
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
