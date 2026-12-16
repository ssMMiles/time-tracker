import SwiftUI
import TimeTrackerCore

/// Week settings saved in UserDefaults (per Mac, not synced).
/// Use as `@WeekSettingsStorage private var weekSettings` in any view.
@propertyWrapper
struct WeekSettingsStorage: DynamicProperty {
    @AppStorage("weekEndWeekday") private var endWeekday = WeekSettings.standard.endWeekday
    @AppStorage("weekEndMinute") private var endMinute = WeekSettings.standard.endMinute
    /// Empty = follow the Mac's time zone.
    @AppStorage("workTimeZoneID") private var timeZoneID = ""

    init() {}

    var wrappedValue: WeekSettings {
        get { WeekSettings(endWeekday: endWeekday, endMinute: endMinute,
                           timeZoneID: timeZoneID.isEmpty ? nil : timeZoneID) }
        nonmutating set {
            endWeekday = newValue.endWeekday
            endMinute = newValue.endMinute
            timeZoneID = newValue.timeZoneID ?? ""
        }
    }

    var projectedValue: Binding<WeekSettings> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

extension WeekSettings {
    /// The work time zone, if it differs from the Mac's right now.
    var otherTimeZone: TimeZone? {
        let tz = timeZone
        return tz.secondsFromGMT() == TimeZone.current.secondsFromGMT() ? nil : tz
    }

    /// Date formatting in the work time zone.
    var dateStyle: Date.FormatStyle {
        var f = Date.FormatStyle()
        f.timeZone = timeZone
        return f
    }

    /// "Sunday at midnight", "Friday at 17:00".
    var summary: String {
        let day = Calendar.current.weekdaySymbols[endWeekday - 1]
        if endMinute == 1440 { return "\(day) at midnight" }
        return "\(day) at \(String(format: "%02d:%02d", endMinute / 60, endMinute % 60))"
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var sync: SyncController
    @EnvironmentObject private var hubstaff: HubstaffController
    @WeekSettingsStorage private var weekSettings

    @State private var syncURL = ""
    @State private var syncToken = ""
    /// Same key and default as `IdleMonitor.thresholdMinutes`.
    @AppStorage("idleThresholdMinutes") private var idleMinutes: Double = 5

    var body: some View {
        Form {
            Section {
                Picker("Week ends on", selection: $weekSettings.endWeekday) {
                    ForEach(Array(Calendar.current.weekdaySymbols.enumerated()), id: \.offset) { i, name in
                        Text(name).tag(i + 1)
                    }
                }
                Toggle("At the end of the day (midnight)", isOn: Binding(
                    get: { weekSettings.endMinute == 1440 },
                    set: { weekSettings.endMinute = $0 ? 1440 : 17 * 60 }
                ))
                if weekSettings.endMinute != 1440 {
                    DatePicker("At", selection: endTimeBinding, displayedComponents: .hourAndMinute)
                }
                Picker("Work time zone", selection: Binding(
                    get: { weekSettings.timeZoneID ?? "" },
                    set: { weekSettings.timeZoneID = $0.isEmpty ? nil : $0 }
                )) {
                    Text("Same as this Mac (\(TimeZone.current.identifier))").tag("")
                    Divider()
                    ForEach(TimeZone.knownTimeZoneIdentifiers.sorted(), id: \.self) { id in
                        Text(Self.zoneLabel(id)).tag(id)
                    }
                }
                let current = ReportPeriod.week.interval(containing: Date(), settings: weekSettings)
                LabeledContent("This week") {
                    Text(current.start.formatted(weekSettings.dateStyle.weekday(.abbreviated).day().month().hour().minute())
                         + " – " +
                         current.end.formatted(weekSettings.dateStyle.weekday(.abbreviated).day().month().hour().minute()))
                        .monospacedDigit()
                }
            } header: {
                Text("Weeks and time zone")
            } footer: {
                Text("Day, week and month totals and the CSV export follow the work time zone (e.g. your employer's). When it differs from this Mac's, entries and exports show times in both.")
                    .foregroundStyle(.secondary)
            }

            Section("Sync") {
                LabeledContent("Status") { syncStatus }
                TextField("Worker URL", text: $syncURL, prompt: Text("https://time-sync.example.workers.dev"))
                SecureField("Token", text: $syncToken)
                HStack {
                    Spacer()
                    Button("Sync Now") { sync.syncNow() }
                        .disabled(!sync.isConfigured)
                    Button("Save") { sync.configure(urlString: syncURL, token: syncToken) }
                }
                Text("Leave both empty and save to turn sync off.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Start and pause Hubstaff with this app", isOn: Binding(
                    get: { hubstaff.isEnabled },
                    set: { model.setHubstaffEnabled($0) }
                ))
                LabeledContent("Status") { hubstaffStatus }
                LabeledContent("Linked projects") {
                    let linked = model.projects.filter { !$0.isDeleted && hubstaff.link(for: $0.id) != nil }
                    Text(linked.isEmpty ? "None" : linked.map(\.name).joined(separator: ", "))
                        .foregroundStyle(linked.isEmpty ? .secondary : .primary)
                }
                if let error = hubstaff.lastError {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
                HStack {
                    Spacer()
                    Button("Check Hubstaff") {
                        hubstaff.refreshStatus()
                        hubstaff.loadProjects()
                    }
                    .disabled(hubstaff.cliURL == nil)
                }
            } header: {
                Text("Hubstaff")
            } footer: {
                Text("Link a project to a Hubstaff project in Edit Project. Starting, switching, pausing or finishing a linked project does the same in the Hubstaff app on this Mac, using Hubstaff's scripted control (beta). The first time, Hubstaff asks for permission: choose Always allow. Links are kept on this Mac only.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchesAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                LabeledContent("Ask about idle time after") {
                    HStack {
                        TextField("Minutes", value: $idleMinutes, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Stepper("Minutes", value: $idleMinutes, in: 1...240)
                            .labelsHidden()
                        Text("minutes")
                    }
                }
            } header: {
                Text("General")
            } footer: {
                Text("The timer pauses when the Mac sleeps. If you're away from the keyboard longer than this while it runs, you're asked whether to keep or remove that time.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if hubstaff.cliURL != nil { hubstaff.refreshStatus() }
            syncURL = sync.baseURL?.absoluteString ?? ""
            syncToken = Keychain.token ?? ""
        }
    }

    @ViewBuilder private var syncStatus: some View {
        switch sync.status {
        case .off:
            Text("Off").foregroundStyle(.secondary)
        case .syncing:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Syncing…") }
        case .synced(let date):
            Text("Synced \(date, format: .relative(presentation: .named))")
        case .failed(let message):
            Text("Failed: \(message)").foregroundStyle(.red).lineLimit(2)
        }
    }

    @ViewBuilder private var hubstaffStatus: some View {
        if hubstaff.cliURL == nil {
            Text("Hubstaff app not found in Applications").foregroundStyle(.secondary)
        } else if let status = hubstaff.status {
            if status.tracking {
                Text("Tracking \(status.projectName ?? status.projectID.map { "project \($0)" } ?? "a project")")
            } else {
                Text("Not tracking").foregroundStyle(.secondary)
            }
        } else {
            Text("Installed").foregroundStyle(.secondary)
        }
    }

    private var endTimeBinding: Binding<Date> {
        Binding(
            get: {
                let m = weekSettings.endMinute
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                weekSettings.endMinute = minutes == 0 ? 1440 : minutes
            }
        )
    }

    /// "Europe/London (GMT+0)"
    static func zoneLabel(_ id: String) -> String {
        guard let tz = TimeZone(identifier: id) else { return id }
        let s = tz.secondsFromGMT()
        let sign = s < 0 ? "-" : "+"
        let h = abs(s) / 3600, m = (abs(s) % 3600) / 60
        return m == 0 ? "\(id) (GMT\(sign)\(h))" : "\(id) (GMT\(sign)\(h):\(String(format: "%02d", m)))"
    }
}
