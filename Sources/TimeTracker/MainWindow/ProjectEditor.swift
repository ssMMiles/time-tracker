import SwiftUI
import TimeTrackerCore

/// Editable copy of a project (or a new one) for `ProjectEditor`.
struct ProjectDraft: Identifiable {
    let id: UUID
    var existingID: UUID?
    var name: String
    var description: String

    init() {
        id = UUID()
        existingID = nil
        name = ""
        description = ""
    }

    init(project: Project) {
        id = project.id
        existingID = project.id
        name = project.name
        description = project.description ?? ""
    }
}

/// Sheet to create a project or change its name and description.
struct ProjectEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State var draft: ProjectDraft
    /// Called with the new project's id after creating one.
    var onCreate: (UUID?) -> Void = { _ in }

    private var isNew: Bool { draft.existingID == nil }
    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "New Project" : "Edit Project").font(.headline)

            Form {
                TextField("Name", text: $draft.name, prompt: Text("e.g. Acme website"))
                TextField("Description", text: $draft.description, prompt: Text("Optional"), axis: .vertical)
                    .lineLimit(3...6)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func save() {
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = description.isEmpty ? nil : description
        if let id = draft.existingID {
            model.updateProject(id, name: trimmedName, description: desc)
            dismiss()
        } else {
            let created = model.addProject(name: trimmedName, description: desc)
            dismiss()
            onCreate(created?.id)
        }
    }
}
