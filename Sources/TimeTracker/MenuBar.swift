import AppKit
import SwiftUI
import TimeTrackerCore

/// What sits in the menu bar: a clock icon, plus project and timer when running.
struct MenuBarLabel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let entry = model.runningEntry {
            let name = model.runningProject?.name ?? "Project"
            Text("\(Image(systemName: "timer")) \(name) \(DurationFormat.clock(entry.duration(now: model.now)))")
                .monospacedDigit()
        } else {
            Image(systemName: "clock")
        }
    }
}

/// The dropdown. Kept deliberately simple: pick a project to start it, pick the
/// running one to stop it. Everything else lives in the main window.
struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let running = model.runningEntry

        if let running, let project = model.runningProject {
            Text("\(project.name): \(DurationFormat.clock(running.duration(now: model.now)))")
            Button("Stop") { model.stop() }
                .keyboardShortcut(".")
            Divider()
        }

        if model.projects.isEmpty {
            Text("No projects yet")
        }
        ForEach(model.projects) { project in
            Button {
                model.toggle(project.id)
            } label: {
                if running?.projectID == project.id {
                    Label("\(project.name) (stop)", systemImage: "stop.fill")
                } else {
                    Label(project.name, systemImage: "play.fill")
                }
            }
        }

        Divider()

        Button("New Project…") { promptNewProject() }
            .keyboardShortcut("n")
        if !model.projects.isEmpty {
            Menu("Remove Project") {
                ForEach(model.projects) { project in
                    Button(project.name) { confirmRemove(project) }
                }
            }
        }

        Divider()

        Button("Open Time Tracker…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: WindowID.main)
        }
        .keyboardShortcut("o")
        Toggle("Launch at Login", isOn: Binding(
            get: { model.launchesAtLogin },
            set: { model.setLaunchAtLogin($0) }
        ))
        Button("Quit Time Tracker") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func promptNewProject() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "Name the project. It starts tracking right away."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Project name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create & Start")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let project = model.addProject(name: field.stringValue) else { return }
        model.start(project.id)
    }

    private func confirmRemove(_ project: Project) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove \"\(project.name)\"?"
        alert.informativeText = "It disappears from the menu. Time already logged stays in your totals and exports."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            model.removeProject(project.id)
        }
    }
}
