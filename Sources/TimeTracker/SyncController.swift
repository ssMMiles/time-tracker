import AppKit
import Foundation
import Security
import TimeTrackerCore

/// Runs sync in the background: on launch, every 5 minutes, and a few seconds
/// after any local change. Server URL lives in UserDefaults, token in Keychain.
@MainActor
final class SyncController: ObservableObject {
    enum Status: Equatable {
        case off
        case syncing
        case synced(Date)
        case failed(String)
    }

    @Published private(set) var status: Status = .off

    private let engine: SyncEngine
    private let didSync: () -> Void
    private var periodic: Timer?
    private var debounce: Timer?

    private static let urlKey = "syncBaseURL"

    init(store: TimeStore, didSync: @escaping () -> Void) {
        self.engine = SyncEngine(store: store)
        self.didSync = didSync
        if isConfigured { status = store.data.lastSyncedAt.map(Status.synced) ?? .syncing }
        periodic = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncNow() }
        }
        syncNow()
    }

    // MARK: - Settings

    var baseURL: URL? {
        UserDefaults.standard.string(forKey: Self.urlKey).flatMap(URL.init(string:))
    }

    var isConfigured: Bool { baseURL != nil && Keychain.token != nil }

    func configure(urlString: String, token: String) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.isEmpty || trimmedToken.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.urlKey)
            Keychain.token = nil
            status = .off
            return
        }
        UserDefaults.standard.set(trimmedURL, forKey: Self.urlKey)
        Keychain.token = trimmedToken
        syncNow()
    }

    // MARK: - Running

    /// Call after local changes; syncs once things settle for a few seconds.
    func scheduleSync() {
        guard isConfigured else { return }
        debounce?.invalidate()
        debounce = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.syncNow() }
        }
    }

    func syncNow() {
        guard let baseURL, let token = Keychain.token else { status = .off; return }
        guard !engine.isSyncing else { return }
        status = .syncing
        Task {
            do {
                try await engine.sync(baseURL: baseURL, token: token)
                status = .synced(Date())
            } catch {
                status = .failed(error.localizedDescription)
            }
            didSync()
        }
    }

    // MARK: - Settings prompt

    func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Sync Settings"
        alert.informativeText = "Your sync Worker's address and token. Leave both empty to turn sync off."

        let urlField = NSTextField(frame: NSRect(x: 0, y: 30, width: 300, height: 24))
        urlField.placeholderString = "https://time-sync.example.workers.dev"
        urlField.stringValue = UserDefaults.standard.string(forKey: Self.urlKey) ?? ""
        let tokenField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        tokenField.placeholderString = "Sync token"
        tokenField.stringValue = Keychain.token ?? ""
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        stack.addSubview(urlField)
        stack.addSubview(tokenField)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = urlField
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            configure(urlString: urlField.stringValue, token: tokenField.stringValue)
        }
    }
}

/// Minimal Keychain wrapper for the sync token.
enum Keychain {
    private static let service = "com.ssmmiles.TimeTracker.sync"
    private static let account = "token"

    static var token: String? {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(base as CFDictionary)
            guard let newValue, let data = newValue.data(using: .utf8) else { return }
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
