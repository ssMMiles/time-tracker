import AppKit
import SwiftUI
import TimeTrackerCore

/// Editable copy of a project (or a new one) for `ProjectEditor`.
struct ProjectDraft: Identifiable {
    let id: UUID
    var existingID: UUID?
    var name: String
    var description: String
    /// "#RRGGBB"; nil on a new project means "next palette colour".
    var colorHex: String?

    init() {
        id = UUID()
        existingID = nil
        name = ""
        description = ""
        colorHex = nil
    }

    init(project: Project) {
        id = project.id
        existingID = project.id
        name = project.name
        description = project.description ?? ""
        colorHex = project.displayColorHex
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
                LabeledContent("Colour") {
                    ColourChooser(hex: $draft.colorHex)
                }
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
            if let hex = draft.colorHex, hex != model.project(id: id)?.displayColorHex {
                model.setProjectColor(id, hex: hex)
            }
            dismiss()
        } else {
            let created = model.addProject(name: trimmedName, description: desc)
            if let created, let hex = draft.colorHex, hex != created.colorHex {
                model.setProjectColor(created.id, hex: hex)
            }
            dismiss()
            onCreate(created?.id)
        }
    }
}

/// Palette swatches plus a custom colour well. Writes "#RRGGBB".
struct ColourChooser: View {
    @Binding var hex: String?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Project.palette, id: \.self) { swatch in
                let selected = hex?.uppercased() == swatch.uppercased()
                Button {
                    hex = swatch
                } label: {
                    Circle()
                        .fill(Color(hex: swatch) ?? .gray)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.8 : 0), lineWidth: 2))
                        .padding(1)
                }
                .buttonStyle(.plain)
                .help(swatch)
            }
            ColorPicker("Custom colour", selection: Binding(
                get: { Color(hex: hex ?? Project.palette[0]) ?? .gray },
                set: { hex = Self.hexString($0) ?? hex }
            ), supportsOpacity: false)
            .labelsHidden()
            .help("Pick any colour")
        }
    }

    static func hexString(_ color: Color) -> String? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}
