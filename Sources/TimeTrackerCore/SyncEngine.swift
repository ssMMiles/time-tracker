import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Client for the sync Worker (see sync-worker/API.md): POST {baseURL}/v1/sync.

public struct SyncRequest: Codable, Sendable {
    public var deviceId: UUID
    public var cursor: String?
    public var limit: Int?
    public var projects: [Project]
    public var entries: [TimeEntry]
}

public struct SyncResponse: Codable, Sendable {
    public var cursor: String
    public var hasMore: Bool
    public var projects: [Project]
    public var entries: [TimeEntry]
    public var applied: [UUID]?
    public var ignored: [UUID]?
    public var serverTime: Date?
}

public enum SyncError: Error, LocalizedError, Equatable {
    case unauthorized
    case cursorAhead
    case server(status: Int, code: String?, message: String?)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "The sync token was rejected."
        case .cursorAhead: return "The sync server was reset."
        case let .server(status, code, message): return message ?? code ?? "Server error \(status)."
        case .badResponse: return "The sync server sent an unexpected response."
        }
    }
}

private struct SyncErrorBody: Decodable {
    struct Detail: Decodable { var code: String; var message: String? }
    var error: Detail
}

/// Pushes local changes and pulls remote ones. Runs on the main actor because
/// `TimeStore` is main-thread only; network waits don't block the UI.
@MainActor
public final class SyncEngine {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public static let maxRecordsPerRequest = 500

    private let store: TimeStore
    private let transport: Transport
    private let clock: () -> Date
    public private(set) var isSyncing = false

    public init(store: TimeStore,
                transport: @escaping Transport = SyncEngine.urlSessionTransport,
                clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.transport = transport
        self.clock = clock
    }

    public nonisolated static func urlSessionTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncError.badResponse }
        return (data, http)
    }

    /// Does one full sync. If the server was reset, starts over from scratch once.
    public func sync(baseURL: URL, token: String) async throws {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await syncOnce(baseURL: baseURL, token: token)
        } catch SyncError.cursorAhead {
            store.resetSyncState()
            try await syncOnce(baseURL: baseURL, token: token)
        }
    }

    /// GET /v1/health, for a connection test.
    public func checkHealth(baseURL: URL) async throws {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/health"))
        request.timeoutInterval = 15
        let (_, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            throw SyncError.server(status: response.statusCode, code: nil, message: nil)
        }
    }

    private func syncOnce(baseURL: URL, token: String) async throws {
        let startedAt = clock()
        let changes = store.changes(since: store.data.lastSyncedAt)

        for chunk in Self.chunks(projects: changes.projects, entries: changes.entries) {
            try await exchange(baseURL: baseURL, token: token, projects: chunk.projects, entries: chunk.entries)
        }
        store.setLastSyncedAt(startedAt)
    }

    /// Sends one batch, then keeps pulling while the server has more.
    private func exchange(baseURL: URL, token: String, projects: [Project], entries: [TimeEntry]) async throws {
        var response = try await post(baseURL: baseURL, token: token, projects: projects, entries: entries)
        apply(response)
        while response.hasMore {
            response = try await post(baseURL: baseURL, token: token, projects: [], entries: [])
            apply(response)
        }
    }

    private func apply(_ response: SyncResponse) {
        if !response.projects.isEmpty || !response.entries.isEmpty {
            store.merge(projects: response.projects, entries: response.entries)
        }
        store.setSyncCursor(response.cursor)
    }

    private func post(baseURL: URL, token: String, projects: [Project], entries: [TimeEntry]) async throws -> SyncResponse {
        let body = SyncRequest(deviceId: store.data.deviceID, cursor: store.data.syncCursor,
                               limit: nil, projects: projects, entries: entries)
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/sync"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = try TimeJSON.encoder().encode(body)

        let (data, response) = try await transport(request)
        switch response.statusCode {
        case 200..<300:
            do { return try TimeJSON.decoder().decode(SyncResponse.self, from: data) }
            catch { throw SyncError.badResponse }
        case 401:
            throw SyncError.unauthorized
        case 409:
            let detail = try? JSONDecoder().decode(SyncErrorBody.self, from: data)
            if detail?.error.code == "cursor_ahead" { throw SyncError.cursorAhead }
            throw SyncError.server(status: 409, code: detail?.error.code, message: detail?.error.message)
        default:
            let detail = try? JSONDecoder().decode(SyncErrorBody.self, from: data)
            throw SyncError.server(status: response.statusCode, code: detail?.error.code, message: detail?.error.message)
        }
    }

    /// Splits changes into batches of at most `maxRecordsPerRequest` records.
    /// Always returns at least one (possibly empty) batch so a sync also pulls.
    static func chunks(projects: [Project], entries: [TimeEntry]) -> [(projects: [Project], entries: [TimeEntry])] {
        let limit = maxRecordsPerRequest
        var result: [(projects: [Project], entries: [TimeEntry])] = []
        var current: (projects: [Project], entries: [TimeEntry]) = ([], [])
        func flushIfFull() {
            if current.projects.count + current.entries.count == limit {
                result.append(current)
                current = ([], [])
            }
        }
        for p in projects { current.projects.append(p); flushIfFull() }
        for e in entries { current.entries.append(e); flushIfFull() }
        if result.isEmpty || !current.projects.isEmpty || !current.entries.isEmpty {
            result.append(current)
        }
        return result
    }
}
