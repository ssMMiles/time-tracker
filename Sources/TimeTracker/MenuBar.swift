import AppKit
import SwiftUI
import TimeTrackerCore

/// The menu bar item: a pill tinted with the selected project's colour holding
/// its name and all-time total, or just a clock icon when nothing is selected.
/// Menu bar labels can only show text and images, so the pill is rendered to an
/// image (re-rendered every tick).
struct MenuBarLabel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let project = model.selectedProject {
            let icon = model.isSelectedRunning ? "timer" : "pause.fill"
            let text = "\(project.name)  \(DurationFormat.clock(model.totalTime(project.id)))"
            if let image = PillRenderer.image(icon: icon, text: text,
                                              color: Color(hex: project.displayColorHex)) {
                Image(nsImage: image)
            } else {
                Text("\(Image(systemName: icon)) \(text)")
            }
        } else {
            Image(systemName: "clock")
        }
    }
}

private struct PillView: View {
    let icon: String
    let text: String
    let color: Color
    let dark: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
        }
        .padding(.horizontal, 8)
        .frame(height: 18)
        .background(Capsule().fill(color.opacity(dark ? 0.32 : 0.2)))
        .overlay(Capsule().strokeBorder(color.opacity(0.65), lineWidth: 1))
        .padding(.vertical, 1)
    }
}

@MainActor
enum PillRenderer {
    static var menuBarIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func image(icon: String, text: String, color: Color) -> NSImage? {
        let dark = menuBarIsDark
        let renderer = ImageRenderer(content: PillView(icon: icon, text: text, color: color, dark: dark)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = false
        return image
    }

    /// A small filled circle in the project's colour, for dropdown rows.
    static func dot(_ color: Color) -> NSImage? {
        let renderer = ImageRenderer(content: Circle().fill(color).frame(width: 9, height: 9).padding(1))
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage else { return nil }
        image.isTemplate = false
        return image
    }
}

extension Color {
    /// "#RRGGBB" (or "RRGGBB"); falls back to gray if it can't be read.
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { self = .gray; return }
        self.init(red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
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
                Toggle(isOn: Binding(
                    get: { model.selectedProject?.id == project.id },
                    set: { _ in model.select(project.id) }
                )) {
                    let title = "\(project.name)  ·  \(DurationFormat.short(model.totalTime(project.id)))"
                    if let dot = PillRenderer.dot(Color(hex: project.displayColorHex)) {
                        Label { Text(title) } icon: { Image(nsImage: dot) }
                    } else {
                        Text(title)
                    }
                }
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
