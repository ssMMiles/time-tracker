// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TimeTracker",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TimeTracker", targets: ["TimeTracker"]),
        .library(name: "TimeTrackerCore", targets: ["TimeTrackerCore"]),
    ],
    targets: [
        // Pure Foundation: data model, local store, merge logic. No UI code here.
        .target(name: "TimeTrackerCore"),
        // The macOS app: menu bar dropdown and main window (SwiftUI + AppKit).
        .executableTarget(name: "TimeTracker", dependencies: ["TimeTrackerCore"]),
        .testTarget(name: "TimeTrackerCoreTests", dependencies: ["TimeTrackerCore"]),
    ]
)
