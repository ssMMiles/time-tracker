import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import TimeTrackerCore

/// In-memory stand-in for the Worker: stores records LWW and hands out a
/// cursor that is the index into its change log.
private final class FakeServer: @unchecked Sendable {
    var projects: [UUID: Project] = [:]
    var entries: [UUID: TimeEntry] = [:]
    var log: [UUID] = []
    var requests: [SyncRequest] = []
    var pageSize = 1000
    var failNextWith: (Int, String)?

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        func reply(_ status: Int, _ body: Data) -> (Data, HTTPURLResponse) {
            (body, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if let (status, code) = failNextWith {
            failNextWith = nil
            return reply(status, Data(#"{"error":{"code":"\#(code)","message":"x"}}"#.utf8))
        }
        let req = try TimeJSON.decoder().decode(SyncRequest.self, from: request.httpBody!)
        requests.append(req)
        for p in req.projects where (projects[p.id]?.updatedAt ?? .distantPast) < p.updatedAt {
            projects[p.id] = p; log.append(p.id)
        }
        for e in req.entries where (entries[e.id]?.updatedAt ?? .distantPast) < e.updatedAt {
            entries[e.id] = e; log.append(e.id)
        }
        let from = Int(req.cursor ?? "0")!
        let to = min(log.count, from + pageSize)
        let ids = log[from..<to]
        let resp = SyncResponse(cursor: String(to), hasMore: to < log.count,
                                projects: ids.compactMap { projects[$0] },
                                entries: ids.compactMap { entries[$0] },
                                applied: nil, ignored: nil, serverTime: Date())
        return reply(200, try TimeJSON.encoder().encode(resp))
    }
}

@MainActor
final class SyncEngineTests: XCTestCase {
    private let base = URL(string: "https://sync.example.com")!

    private func makeStore() -> TimeStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("data.json")
        return TimeStore(fileURL: url)
    }

    private func engine(_ store: TimeStore, _ server: FakeServer) -> SyncEngine {
        SyncEngine(store: store, transport: { try server.handle($0) })
    }

    func testTwoDevicesConverge() async throws {
        let server = FakeServer()
        let mac = makeStore(), laptop = makeStore()
        let a = mac.addProject(name: "A")
        mac.start(projectID: a.id)
        try await engine(mac, server).sync(baseURL: base, token: "t")
        try await engine(laptop, server).sync(baseURL: base, token: "t")

        XCTAssertEqual(laptop.projects.map(\.name), ["A"])
        XCTAssertEqual(laptop.runningEntry?.projectID, a.id)
        XCTAssertEqual(server.requests.last?.cursor, nil)

        laptop.renameProject(id: a.id, to: "A renamed")
        try await engine(laptop, server).sync(baseURL: base, token: "t")
        try await engine(mac, server).sync(baseURL: base, token: "t")
        XCTAssertEqual(mac.projects.map(\.name), ["A renamed"])
    }

    func testOnlyChangesSinceLastSyncArePushed() async throws {
        let server = FakeServer()
        let store = makeStore()
        store.addProject(name: "A")
        let e = engine(store, server)
        try await e.sync(baseURL: base, token: "t")
        try await e.sync(baseURL: base, token: "t")
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests[0].projects.count, 1)
        XCTAssertEqual(server.requests[1].projects.count, 0)
    }

    func testPagesWhileHasMore() async throws {
        let server = FakeServer()
        server.pageSize = 2
        let a = makeStore()
        for i in 0..<5 { a.addProject(name: "P\(i)") }
        try await engine(a, server).sync(baseURL: base, token: "t")
        let b = makeStore()
        try await engine(b, server).sync(baseURL: base, token: "t")
        XCTAssertEqual(b.projects.count, 5)
    }

    func testCursorAheadResetsAndRetries() async throws {
        let server = FakeServer()
        let store = makeStore()
        store.addProject(name: "A")
        try await engine(store, server).sync(baseURL: base, token: "t")

        let fresh = FakeServer()
        fresh.failNextWith = (409, "cursor_ahead")
        try await engine(store, fresh).sync(baseURL: base, token: "t")
        XCTAssertEqual(fresh.projects.count, 1, "everything re-pushed after reset")
    }

    func testUnauthorized() async {
        let server = FakeServer()
        server.failNextWith = (401, "unauthorized")
        do {
            try await engine(makeStore(), server).sync(baseURL: base, token: "bad")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? SyncError, .unauthorized)
        }
    }

    func testChunking() {
        let ps = (0..<300).map { _ in Project(name: "p", createdAt: Date()) }
        let es = (0..<450).map { _ in TimeEntry(projectID: UUID(), start: Date(), end: Date()) }
        let chunks = SyncEngine.chunks(projects: ps, entries: es)
        XCTAssertEqual(chunks.map { $0.projects.count + $0.entries.count }, [500, 250])
        XCTAssertEqual(SyncEngine.chunks(projects: [], entries: []).count, 1)
    }
}
