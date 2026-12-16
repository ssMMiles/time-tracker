import AppKit
import SwiftUI
import TimeTrackerCore

/// The menu bar item: selected project and its all-time total,
/// or just a clock icon when nothing is selected.
struct MenuBarLabel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let project = model.selectedProject {
            let icon = model.isSelectedRunning ? "timer" : "pause.circle"
            Text("\(Image(systemName: icon)) \(project.name) \(DurationFormat.clock(model.totalTime(project.id)))")
                .monospacedDigit()
        } else {
            Image(systemName: "clock")
        }
    }
}

/// The dropdown, kept minimal:
///   Start/Pause, Finish        (only when a project is selected)
///   ─────
///   open projects with all-time totals (pick one; doesn't start it, pauses anything running)
///   "Add Project…" when there are none open (opens the Edit window)
///   ─────
///   Edit…  (main window: breakdowns, export, manual time, projects, settings)
///   Quit
struct MenuContent: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if model.selectedProject != nil {
            if model.isSelectedRunning {
                Button("Pause") { model.pause() }
            } else {
                Button("Start") { model.startSelected() }
            }
            Button("Finish") { model.finish() }  // marks the project done
            Divider()
        }

        if model.openProjects.isEmpty {
            Button("Add Project…") { openEditWindow() }
        } else {
            ForEach(model.openProjects) { project in
                Toggle("\(project.name)  ·  \(DurationFormat.short(model.totalTime(project.id)))", isOn: Binding(
                    get: { model.selectedProject?.id == project.id },
                    set: { _ in model.select(project.id) }
                ))
            }
        }

        Divider()

        Button("Edit…") { openEditWindow() }
            .keyboardShortcut("e")
        Button("Quit Time Tracker") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func openEditWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: WindowID.main)
    }
}
