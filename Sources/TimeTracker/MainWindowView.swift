import SwiftUI
import TimeTrackerCore

/// The "Edit" window: projects on the left; on the right, the selected
/// project's time broken down by day, week or month, with its entries.
/// Add time by hand, remove entries, manage projects and export CSV here.
struct MainWindowView: View {
    @EnvironmentObject private var model: AppModel

    @State private var selection: SidebarItem? = .all
    @State private var period: ReportPeriod = .week
    /// Any date inside the period on screen.
    @State private var anchor = Date()

    @State private var addingTime: EntryDraft?
    @State private var editingProject: ProjectDraft?
    @State private var pendingRemove: Project?
    @State private var showingExport = false
    @WeekSettingsStorage private var weekSettings

    private var selectedProjectID: UUID? {
        if case .project(let id) = selection { return id }
        return nil
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            if selection == .settings {
                SettingsView()
            } else {
                ReportView(projectID: selectedProjectID, period: $period, anchor: $anchor,
                           onEditProject: { editingProject = ProjectDraft(project: $0) },
                           onRemoveProject: { pendingRemove = $0 },
                           onAddProject: { editingProject = ProjectDraft() })
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    let day = period.interval(containing: anchor, settings: weekSettings).contains(Date()) ? Date() : anchor
                    addingTime = EntryDraft.new(projectID: selectedProjectID ?? model.projects.first?.id, day: day)
                } label: {
                    Label("Add Time", systemImage: "plus.circle")
                }
                .help("Add time by hand, in minutes or as a time range")
                .disabled(model.projects.isEmpty)

                Button {
                    showingExport = true
                } label: {
                    Label("Export CSV", systemImage: "square.and.arrow.up")
                }
                .help("Export entries for a date range as CSV")
            }
        }
        .sheet(item: $addingTime) { draft in
            EntryEditor(draft: draft)
        }
        .sheet(item: $editingProject) { draft in
            ProjectEditor(draft: draft) { created in
                if let created { selection = .project(created) }
            }
        }
        .sheet(isPresented: $showingExport) {
            ExportSheet(initialRange: period.interval(containing: anchor, settings: weekSettings),
                        projectID: selectedProjectID)
        }
        .confirmationDialog(
            "Remove \"\(pendingRemove?.name ?? "")\"?",
            isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let p = pendingRemove {
                    model.removeProject(p.id)
                    if selection == .project(p.id) { selection = .all }
                }
                pendingRemove = nil
            }
        } message: {
            Text("It disappears from the menu. Time already logged stays in All Projects totals and exports.")
        }
        .onAppear {
            // First launch: go straight to creating a project.
            if model.openProjects.isEmpty { editingProject = ProjectDraft() }
        }
    }

    private var sidebar: some View {
        List(selection: $selection) {
            Label("All Projects", systemImage: "square.grid.2x2")
                .tag(SidebarItem.all)

            Section("Projects") {
                ForEach(model.openProjects) { project in
                    sidebarRow(project)
                }
            }

            let done = model.projects.filter(\.isDone)
            if !done.isEmpty {
                Section("Done") {
                    ForEach(done) { project in
                        sidebarRow(project).foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Label("Settings", systemImage: "gearshape")
                    .tag(SidebarItem.settings)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    editingProject = ProjectDraft()
                } label: {
                    Label("New Project", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(10)
        }
        .onDeleteCommand {
            if let id = selectedProjectID { pendingRemove = model.project(id: id) }
        }
    }

    private func sidebarRow(_ project: Project) -> some View {
        HStack(spacing: 8) {
            ProjectDot(project: project)
            Text(project.name).lineLimit(1)
            Spacer()
            if model.runningEntry?.projectID == project.id {
                Image(systemName: "timer").foregroundStyle(.secondary).help("Running")
            }
        }
        .tag(SidebarItem.project(project.id))
        .contextMenu {
            Button("Edit Project…") { editingProject = ProjectDraft(project: project) }
            Button(project.isDone ? "Reopen Project" : "Mark as Done") {
                model.setProjectDone(project.id, !project.isDone)
            }
            Divider()
            Button("Remove Project…", role: .destructive) { pendingRemove = project }
        }
    }
}

enum SidebarItem: Hashable {
    case all
    case project(UUID)
    case settings
}

extension Project {
    /// The project's color, or a stable fallback derived from its id.
    var color: Color {
        if let hex = colorHex, let c = Color(hex: hex) { return c }
        let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .brown]
        let index = id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[index % palette.count]
    }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }
}

struct ProjectDot: View {
    let project: Project?
    var body: some View {
        Circle()
            .fill(project?.color ?? .gray)
            .frame(width: 8, height: 8)
    }
}
