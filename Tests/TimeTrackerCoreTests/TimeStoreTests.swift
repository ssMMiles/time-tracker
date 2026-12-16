import XCTest
@testable import TimeTrackerCore

final class TimeStoreTests: XCTestCase {
    private var url: URL!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
    }

    private func makeStore() -> TimeStore { TimeStore(fileURL: url, clock: { [unowned self] in self.now }) }

    func testStartSwitchStop() {
        let store = makeStore()
        let a = store.addProject(name: "Client A")
        let b = store.addProject(name: " Client B ")
        XCTAssertEqual(store.projects.map(\.name), ["Client A", "Client B"])

        store.start(projectID: a.id)
        now += 600
        store.toggle(projectID: b.id) // switches
        XCTAssertEqual(store.runningEntry?.projectID, b.id)
        now += 300
        store.toggle(projectID: b.id) // stops
        XCTAssertNil(store.runningEntry)

        let durations = store.entries.map { $0.duration(now: now) }.sorted()
        XCTAssertEqual(durations, [300, 600])
    }

    func testPersistsAndReloads() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.start(projectID: a.id)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.data, store.data)
        XCTAssertEqual(reloaded.runningEntry?.projectID, a.id)
    }

    func testRemoveProjectStopsTimerAndKeepsEntries() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.start(projectID: a.id)
        now += 60
        store.removeProject(id: a.id)
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertNil(store.runningEntry)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.project(id: a.id)?.name, "A")
    }

    func testDurationClippedToInterval() {
        let start = Date(timeIntervalSince1970: 0)
        let e = TimeEntry(projectID: UUID(), start: start, end: start + 7200)
        let window = DateInterval(start: start + 3600, duration: 86400)
        XCTAssertEqual(e.duration(in: window), 3600)
    }

    func testMergeLastWriteWins() {
        let store = makeStore()
        let a = store.addProject(name: "Old name")
        var remote = a
        remote.name = "New name"
        remote.updatedAt = now + 10
        var stale = a
        stale.name = "Stale"
        stale.updatedAt = now - 10
        let newProject = Project(name: "From laptop", createdAt: now)

        store.merge(projects: [remote, newProject], entries: [])
        store.merge(projects: [stale], entries: [])
        XCTAssertEqual(store.projects.map(\.name), ["New name", "From laptop"])
    }

    func testMergeKeepsOnlyOneRunningEntry() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.start(projectID: a.id)
        let other = TimeEntry(projectID: a.id, start: now + 100, updatedAt: now + 100)
        store.merge(projects: [], entries: [other])
        XCTAssertEqual(store.data.entries.filter(\.isRunning).count, 1)
        XCTAssertEqual(store.runningEntry?.id, other.id)
    }

    func testJSONDatesAreISO8601WithMillis() throws {
        let d = Date(timeIntervalSince1970: 1_800_000_000.5)
        let json = String(data: try TimeJSON.encoder().encode(["d": d]), encoding: .utf8)!
        XCTAssertTrue(json.contains("2027-01-15T08:00:00.500Z"), json)
    }
}
