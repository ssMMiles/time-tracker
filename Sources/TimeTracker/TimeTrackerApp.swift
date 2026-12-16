import SwiftUI

@main
struct TimeTrackerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(model)
        } label: {
            MenuBarLabel()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.menu)

        Window("Time Tracker", id: WindowID.main) {
            MainWindowView()
                .environmentObject(model)
                .environmentObject(model.sync)
                .environmentObject(model.hubstaff)
        }
        .defaultSize(width: 900, height: 600)
    }
}

enum WindowID {
    static let main = "main"
}
