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

    func testHourlyRateEarnings() throws {
        let store = makeStore()
        let a = store.addProject(name: "A")
        XCTAssertNil(store.project(id: a.id)?.earnings(for: 3600))

        store.setProjectRate(id: a.id, hourlyRate: 90, currencyCode: " gbp ")
        let p = try XCTUnwrap(store.project(id: a.id))
        XCTAssertEqual(p.currencyCode, "GBP")
        XCTAssertEqual(p.earnings(for: 1800), 45)

        store.start(projectID: a.id)
        now += 1200
        XCTAssertEqual(p.earnings(for: store.totalTime(projectID: a.id, now: now)), 30)

        // Survives a reload; clearing the rate removes it.
        XCTAssertEqual(makeStore().project(id: a.id)?.hourlyRate, 90)
        store.setProjectRate(id: a.id, hourlyRate: 0, currencyCode: nil)
        XCTAssertNil(store.project(id: a.id)?.hourlyRate)
        XCTAssertNil(store.project(id: a.id)?.currencyCode)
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

final class SelectionTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> TimeStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
        return TimeStore(fileURL: url, clock: { [unowned self] in self.now })
    }

    func testSelectStartPauseFinish() {
        let store = makeStore()
        let a = store.addProject(name: "A", description: "  ")
        let b = store.addProject(name: "B", description: "Client work")
        XCTAssertNil(a.description)
        XCTAssertEqual(b.description, "Client work")

        store.select(projectID: a.id)
        XCTAssertNil(store.runningEntry, "selecting doesn't start")
        store.startSelected()
        now += 600
        store.pause()
        XCTAssertFalse(store.isSelectedRunning)
        now += 1000
        store.startSelected()
        now += 300
        XCTAssertEqual(store.selectedSessionTotal(now: now), 900)

        store.select(projectID: b.id) // pauses A
        XCTAssertNil(store.runningEntry)
        XCTAssertEqual(store.selectedProject?.id, b.id)
        XCTAssertEqual(store.selectedSessionTotal(now: now), 0)

        store.startSelected()
        now += 60
        store.finish()
        XCTAssertNil(store.runningEntry)
        XCTAssertNil(store.selectedProject)
        XCTAssertEqual(store.entries.count, 3)
        XCTAssertEqual(store.openProjects.map(\.name), ["A"], "finished B hidden from dropdown")
        XCTAssertEqual(store.projects.count, 2, "but still listed for the Edit window")

        store.setProjectDone(id: b.id, false)
        XCTAssertEqual(store.openProjects.count, 2)
        store.setProjectDone(id: a.id, true)
        XCTAssertEqual(store.openProjects.map(\.name), ["B"])
    }

    func testAddMinutes() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        let e = store.addMinutes(45, projectID: a.id)
        XCTAssertEqual(e.duration(now: now), 2700)
        XCTAssertEqual(e.end, now)
    }

    func testRemovingSelectedProjectClearsSelection() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.select(projectID: a.id)
        store.removeProject(id: a.id)
        XCTAssertNil(store.selectedProject)
    }
}

final class IdleTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> TimeStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
        return TimeStore(fileURL: url, clock: { [unowned self] in self.now })
    }

    func testRemoveIdleAndResume() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.start(projectID: a.id)
        let entry = store.runningEntry!
        now += 3600 // 20 min work then 40 min idle
        store.removeIdleTime(entryID: entry.id, idleStart: entry.start + 1200, resume: true)
        XCTAssertEqual(store.totalTime(projectID: a.id, now: now), 1200)
        XCTAssertEqual(store.runningEntry?.projectID, a.id)
        now += 60
        XCTAssertEqual(store.totalTime(projectID: a.id, now: now), 1260)
    }

    func testSleepThenTrimIdleBeforeSleep() {
        let store = makeStore()
        let a = store.addProject(name: "A")
        store.start(projectID: a.id)
        now += 3600
        let stopped = store.stopRunning(at: now)!
        XCTAssertNil(store.runningEntry)
        store.removeIdleTime(entryID: stopped.id, idleStart: stopped.start + 600, resume: true)
        XCTAssertNil(store.runningEntry, "a stopped entry isn't resumed")
        XCTAssertEqual(store.totalTime(projectID: a.id, now: now), 600)
    }
}

final class ColorTests: XCTestCase {
    func testNewProjectsGetDistinctColorsAndOldOnesAFallback() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
        let store = TimeStore(fileURL: url)
        let a = store.addProject(name: "A"), b = store.addProject(name: "B")
        XCTAssertEqual(a.colorHex, Project.palette[0])
        XCTAssertEqual(b.colorHex, Project.palette[1])
        let legacy = Project(name: "Old", createdAt: Date())
        XCTAssertNil(legacy.colorHex)
        XCTAssertEqual(legacy.displayColorHex, legacy.displayColorHex)
        XCTAssertTrue(Project.palette.contains(legacy.displayColorHex))
    }
}
