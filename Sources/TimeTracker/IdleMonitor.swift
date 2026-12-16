import AppKit
import CoreGraphics
import Foundation
import TimeTrackerCore

/// Pauses the timer when the Mac sleeps, and notices when you've been away
/// from the keyboard and mouse while a timer runs. When you come back (or wake
/// the Mac) it asks whether to remove the idle time.
@MainActor
final class IdleMonitor {
    /// Minutes without input before time counts as idle. Settable from the
    /// Edit window's settings; defaults to 5.
    static let thresholdKey = "idleThresholdMinutes"
    static var thresholdMinutes: Double {
        get {
            let v = UserDefaults.standard.double(forKey: thresholdKey)
            return v > 0 ? v : 5
        }
        set { UserDefaults.standard.set(newValue, forKey: thresholdKey) }
    }

    private weak var model: AppModel?
    private var poll: Timer?
    /// When the current idle stretch began, for the running entry.
    private var idleStart: Date?
    private var idleEntryID: UUID?
    private var isPrompting = false
    private var observers: [NSObjectProtocol] = []

    init(model: AppModel) {
        self.model = model
        poll = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.willSleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.didWake() }
        })
    }

    private static var secondsSinceInput: TimeInterval {
        // ~0 = any input event type.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private var thresholdSeconds: TimeInterval { Self.thresholdMinutes * 60 }

    private func check() {
        guard let model, !isPrompting else { return }
        guard let running = model.runningEntry else { reset(); return }
        if idleEntryID != nil, idleEntryID != running.id { reset() }

        let idle = Self.secondsSinceInput
        if idleStart == nil, idle >= thresholdSeconds {
            // Idle began when the last input happened, but not before the entry.
            idleStart = max(running.start, Date().addingTimeInterval(-idle))
            idleEntryID = running.id
        } else if let start = idleStart, idle < 10 {
            prompt(entryID: running.id, idleStart: start, stillRunning: true)
        }
    }

    private func willSleep() {
        guard let model, let running = model.runningEntry else { return }
        // If we were already idle, remember from when, so we can ask on wake.
        let idle = Self.secondsSinceInput
        if idleStart == nil, idle >= thresholdSeconds {
            idleStart = max(running.start, Date().addingTimeInterval(-idle))
        }
        idleEntryID = running.id
        model.change { $0.stopRunning(at: Date()) }
    }

    private func didWake() {
        guard let start = idleStart, let entryID = idleEntryID else { reset(); return }
        prompt(entryID: entryID, idleStart: start, stillRunning: false)
    }

    private func prompt(entryID: UUID, idleStart: Date, stillRunning: Bool) {
        guard let model else { return }
        isPrompting = true
        defer { isPrompting = false; reset() }

        let minutes = Int(Date().timeIntervalSince(idleStart) / 60)
        let since = idleStart.formatted(date: .omitted, time: .shortened)
        let name = model.store.data.entries.first { $0.id == entryID }
            .flatMap { model.project(id: $0.projectID)?.name } ?? "this project"

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if stillRunning {
            alert.messageText = "You've been idle since \(since)"
            alert.informativeText = "About \(minutes) min with no activity while tracking \(name). Remove that time?"
            alert.addButton(withTitle: "Remove & Keep Tracking")
            alert.addButton(withTitle: "Remove & Pause")
            alert.addButton(withTitle: "Keep Time")
        } else {
            alert.messageText = "Paused \(name) while your Mac slept"
            alert.informativeText = "You were idle from \(since) before it went to sleep (about \(minutes) min ago). Remove the idle time before sleep?"
            alert.addButton(withTitle: "Remove Idle Time")
            alert.addButton(withTitle: "Keep Time")
        }

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            model.change { $0.removeIdleTime(entryID: entryID, idleStart: idleStart, resume: true) }
        case .alertSecondButtonReturn where stillRunning:
            model.change { $0.removeIdleTime(entryID: entryID, idleStart: idleStart, resume: false) }
        default:
            break
        }
    }

    private func reset() {
        idleStart = nil
        idleEntryID = nil
    }
}
