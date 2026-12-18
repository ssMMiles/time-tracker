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
    /// Hourly rate as typed; blank means no rate.
    var rateText: String
    var currencyCode: String

    init() {
        id = UUID()
        existingID = nil
        name = ""
        description = ""
        colorHex = nil
        rateText = ""
        currencyCode = MoneyFormat.localCurrencyCode
    }

    init(project: Project) {
        id = project.id
        existingID = project.id
        name = project.name
        description = project.description ?? ""
        colorHex = project.displayColorHex
        rateText = project.hourlyRate.map(RateField.text(for:)) ?? ""
        currencyCode = project.currencyCode ?? MoneyFormat.localCurrencyCode
    }

    /// The typed rate, or nil when blank, zero or not a number.
    var hourlyRate: Double? { RateField.parse(rateText) }
}

enum RateField {
    /// Accepts "85", "85.50" or "85,50" (and ignores a leading currency sign).
    static func parse(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces)
            .filter { $0.isNumber || $0 == "." || $0 == "," }
            .replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v > 0, v.isFinite else { return nil }
        return v
    }

    static func text(for rate: Double) -> String {
        rate == rate.rounded() ? String(Int(rate)) : String(format: "%.2f", rate)
    }
}

/// Sheet to create a project or change its name and description.
struct ProjectEditor: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hubstaff: HubstaffController
    @Environment(\.dismiss) private var dismiss

    @State var draft: ProjectDraft
    /// Linked Hubstaff project (this Mac only); nil = not linked.
    @State private var hubstaffID: Int?
    /// Typed id, for when Hubstaff's project list can't be loaded.
    @State private var hubstaffIDText = ""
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
                rateSection
                hubstaffSection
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
        .frame(width: 440)
        .onAppear {
            hubstaffID = draft.existingID.flatMap(hubstaff.link(for:))
            hubstaffIDText = hubstaffID.map(String.init) ?? ""
            if hubstaff.cliURL != nil, hubstaff.projects.isEmpty { hubstaff.loadProjects() }
        }
    }

    private var rateSection: some View {
        LabeledContent("Hourly rate") {
            HStack {
                TextField("Hourly rate", text: $draft.rateText, prompt: Text("None"))
                    .labelsHidden()
                    .frame(width: 90)
                Picker("Currency", selection: $draft.currencyCode) {
                    ForEach(MoneyFormat.pickerCodes, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(width: 90)
                Text("per hour").foregroundStyle(.secondary)
            }
        }
        .help("Earnings tick up next to the time in the menu bar. Leave blank for no rate.")
    }

    @ViewBuilder private var hubstaffSection: some View {
        if hubstaff.cliURL == nil {
            LabeledContent("Hubstaff") {
                Text("Not installed").foregroundStyle(.secondary)
            }
        } else if hubstaff.projects.isEmpty {
            LabeledContent("Hubstaff project ID") {
                HStack {
                    TextField("Hubstaff project ID", text: $hubstaffIDText, prompt: Text("None"))
                        .labelsHidden()
                    if hubstaff.isLoadingProjects {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Load list") { hubstaff.loadProjects() }
                    }
                }
            }
        } else {
            Picker("Hubstaff project", selection: $hubstaffID) {
                Text("None").tag(Int?.none)
                Divider()
                ForEach(hubstaff.projects) { p in
                    Text(p.label).tag(Int?.some(p.id))
                }
                // Keep a link to a project Hubstaff no longer lists visible.
                if let id = hubstaffID, hubstaff.project(id: id) == nil {
                    Text("Project \(id)").tag(Int?.some(id))
                }
            }
        }
    }

    /// The link to save, from the picker or the typed id.
    private var chosenHubstaffID: Int? {
        if hubstaff.projects.isEmpty {
            return Int(hubstaffIDText.trimmingCharacters(in: .whitespaces))
        }
        return hubstaffID
    }

    private func save() {
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = description.isEmpty ? nil : description
        let link = hubstaff.cliURL == nil ? nil : chosenHubstaffID
        if let id = draft.existingID {
            model.updateProject(id, name: trimmedName, description: desc)
            if let hex = draft.colorHex, hex != model.project(id: id)?.displayColorHex {
                model.setProjectColor(id, hex: hex)
            }
            model.setProjectRate(id, hourlyRate: draft.hourlyRate, currencyCode: draft.currencyCode)
            if hubstaff.cliURL != nil, link != hubstaff.link(for: id) { model.setHubstaffLink(link, for: id) }
            dismiss()
        } else {
            let created = model.addProject(name: trimmedName, description: desc)
            if let created, let hex = draft.colorHex, hex != created.colorHex {
                model.setProjectColor(created.id, hex: hex)
            }
            if let created, let rate = draft.hourlyRate {
                model.setProjectRate(created.id, hourlyRate: rate, currencyCode: draft.currencyCode)
            }
            if let created, let link { model.setHubstaffLink(link, for: created.id) }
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
