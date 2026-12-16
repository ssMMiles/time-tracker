import SwiftUI
import TimeTrackerCore

/// Placeholder. The main window (totals by day and week, editing entries,
/// managing projects, CSV export) is built separately; replace this view.
struct MainWindowView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(model.entries) { entry in
            HStack {
                Text(model.project(id: entry.projectID)?.name ?? "Unknown")
                Spacer()
                Text(entry.start, style: .date)
                Text(DurationFormat.short(entry.duration(now: model.now)))
                    .monospacedDigit()
            }
        }
        .frame(minWidth: 480, minHeight: 320)
    }
}
