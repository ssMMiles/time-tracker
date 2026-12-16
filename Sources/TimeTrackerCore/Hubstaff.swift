import Foundation

/// A project in the Hubstaff desktop app, as listed by `HubstaffCLI projects`.
public struct HubstaffProject: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var organizationName: String?

    public init(id: Int, name: String, organizationName: String? = nil) {
        self.id = id
        self.name = name
        self.organizationName = organizationName
    }

    /// "Website (Acme Ltd)" when the organization is known.
    public var label: String {
        organizationName.map { "\(name) (\($0))" } ?? name
    }
}

/// What `HubstaffCLI status` reports.
public struct HubstaffStatus: Equatable, Sendable {
    public var tracking: Bool
    public var projectID: Int?
    public var projectName: String?

    public init(tracking: Bool, projectID: Int? = nil, projectName: String? = nil) {
        self.tracking = tracking
        self.projectID = projectID
        self.projectName = projectName
    }
}

/// Parses output of the Hubstaff desktop app's scripted control tool
/// (`Hubstaff.app/Contents/MacOS/HubstaffCLI`, a Hubstaff beta feature).
/// Hubstaff documents the fields but not the exact layout, so the parsers
/// accept JSON in any nesting and fall back to tab/column separated lines.
public enum HubstaffOutput {
    public static func projects(from output: String) -> [HubstaffProject] {
        if let json = jsonObject(output) {
            var found: [HubstaffProject] = []
            collectProjects(json, into: &found, organization: nil)
            return unique(found)
        }
        return unique(output.split(whereSeparator: \.isNewline).compactMap(projectLine))
    }

    public static func status(from output: String) -> HubstaffStatus? {
        guard let dict = jsonObject(output) as? [String: Any] else { return nil }
        let active = (dict["active_project"] ?? dict["activeProject"]) as? [String: Any]
        return HubstaffStatus(
            tracking: bool(dict["tracking"]) ?? false,
            projectID: active.flatMap { int($0["id"]) },
            projectName: active?["name"] as? String
        )
    }

    // MARK: - JSON

    private static func jsonObject(_ output: String) -> Any? {
        // Skip any log noise before the JSON starts.
        guard let start = output.firstIndex(where: { $0 == "{" || $0 == "[" }),
              let data = String(output[start...]).data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func collectProjects(_ value: Any, into found: inout [HubstaffProject], organization: String?) {
        if let array = value as? [Any] {
            for item in array { collectProjects(item, into: &found, organization: organization) }
            return
        }
        guard let dict = value as? [String: Any] else { return }
        let orgName = (dict["organization_name"] ?? dict["organizationName"]) as? String
            ?? (dict["organization"] as? [String: Any])?["name"] as? String
            ?? dict["organization"] as? String
            ?? organization
        let hasChildren = dict["projects"] != nil
        if !hasChildren, let id = int(dict["id"]), let name = dict["name"] as? String {
            found.append(HubstaffProject(id: id, name: name, organizationName: orgName))
            return
        }
        // An organization object holding its projects names them.
        let childOrg = hasChildren ? (dict["name"] as? String ?? orgName) : orgName
        for key in dict.keys.sorted() {
            let child = dict[key]!
            if child is [Any] || child is [String: Any] {
                collectProjects(child, into: &found, organization: childOrg)
            }
        }
    }

    // MARK: - Plain text

    /// "123<TAB>Website<TAB>45<TAB>Acme", "123 | Website" or "123  Website".
    private static func projectLine(_ line: Substring) -> HubstaffProject? {
        let text = line.trimmingCharacters(in: .whitespaces)
        let columns = text.components(separatedBy: CharacterSet(charactersIn: "\t|"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if columns.count >= 2, let id = Int(columns[0]) {
            let org = columns.count >= 4 ? columns[3] : nil
            return HubstaffProject(id: id, name: columns[1], organizationName: org)
        }
        let digits = text.prefix(while: \.isNumber)
        guard !digits.isEmpty, let id = Int(digits) else { return nil }
        let rest = text.dropFirst(digits.count)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":-,")))
        return rest.isEmpty ? nil : HubstaffProject(id: id, name: rest)
    }

    // MARK: - Helpers

    private static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return ["true", "yes", "1"].contains(s.lowercased()) }
        return nil
    }

    private static func unique(_ projects: [HubstaffProject]) -> [HubstaffProject] {
        var seen = Set<Int>()
        return projects.filter { seen.insert($0.id).inserted }
    }
}

/// Decides which HubstaffCLI command (if any) brings Hubstaff in line with
/// our timer. Pure so it can be tested; `HubstaffController` runs the commands.
public struct HubstaffReconciler: Equatable, Sendable {
    public enum Command: Equatable, Sendable {
        case start(projectID: Int)
        case stop
    }

    /// The Hubstaff project we last told Hubstaff to track (nil = stopped,
    /// or never touched).
    public private(set) var applied: Int?

    public init(applied: Int? = nil) { self.applied = applied }

    /// `desired` is the Hubstaff project linked to our running project, or
    /// nil when nothing linked is running.
    public mutating func command(for desired: Int?) -> Command? {
        guard desired != applied else { return nil }
        applied = desired
        return desired.map { .start(projectID: $0) } ?? .stop
    }
}
