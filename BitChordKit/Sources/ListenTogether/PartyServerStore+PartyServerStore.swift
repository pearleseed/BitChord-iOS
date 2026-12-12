import BitChordCore
import Foundation

// MARK: - Persistence

/// Party server configs live here — not in `AppSettings`, which holds only audio/playback/
/// appearance preferences on both platforms. (Ports the `SharedPreferences` half of
/// `ListenTogether`: server URL, nickname, device id, live membership token, kick ledger.)
public final class PartyServerStore: @unchecked Sendable {
    private struct Record: Codable {
        var customServer: String = ""
        var nickname: String = ""
        var deviceId: String?
        var partyCode: String?
        var partyToken: String?
        var kickedUntil: [String: Int64] = [:]
    }

    private let files: JSONFileStore
    private let fileName = "party-server.json"
    private let lock = NSLock()
    private var record: Record
    public let defaultServer: String
    private let wallNowMs: () -> Int64

    public init(
        files: JSONFileStore,
        defaultServer: String,
        wallNowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.files = files
        self.defaultServer = defaultServer
        self.wallNowMs = wallNowMs
        self.record = (try? files.load(Record.self, from: fileName)) ?? Record()
        // Normalize a saved address once, so an upgrade that tightens validation
        // cannot wedge the install on its own stored preference.
        if case .valid(let url) = PartyServerConfig.parseAndNormalizeServerUrl(record.customServer) {
            record.customServer = url
        } else {
            record.customServer = ""
        }
    }

    public static func standard(defaultServer: String) -> PartyServerStore {
        PartyServerStore(files: .applicationSupport("ListenTogether"), defaultServer: defaultServer)
    }

    public var customServer: String {
        lock.withLock { record.customServer }
    }

    public func setCustomServer(_ normalizedUrl: String) {
        lock.withLock {
            record.customServer = normalizedUrl
            saveLocked()
        }
    }

    public var nickname: String {
        lock.withLock { record.nickname }
    }

    public func setNickname(_ value: String) {
        lock.withLock {
            record.nickname = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            saveLocked()
        }
    }

    /// This install's identity to the party, independent of who is signed in: it has to
    /// survive sign-outs, account switches and process death (so a rejoin reclaims a slot
    /// instead of taking a sixth), and must not survive an uninstall.
    public var deviceId: String {
        lock.withLock {
            if let id = record.deviceId { return id }
            let id = UUID().uuidString
            record.deviceId = id
            saveLocked()
            return id
        }
    }

    public func saveMembership(code: String, token: String) {
        lock.withLock {
            record.partyCode = code
            record.partyToken = token
            saveLocked()
        }
    }

    public func clearMembership() {
        lock.withLock {
            record.partyCode = nil
            record.partyToken = nil
            saveLocked()
        }
    }

    public func savedMembership() -> (code: String, token: String)? {
        lock.withLock {
            guard let code = record.partyCode, !code.isEmpty,
                let token = record.partyToken, !token.isEmpty
            else { return nil }
            return (code, token)
        }
    }

    /// Parties this device was removed from, as code → lapse epoch ms, pruned on every read.
    /// Held here rather than on the server, which forgets a party minutes after it empties.
    public func recentKicks() -> [String: Int64] {
        lock.withLock {
            let now = wallNowMs()
            let live = record.kickedUntil.filter { $0.value > now }
            if live.count != record.kickedUntil.count {
                record.kickedUntil = live
                saveLocked()
            }
            return live
        }
    }

    public func recordKick(code: String) {
        let normalized = PartyCode.normalize(code)
        guard !normalized.isEmpty else { return }
        lock.withLock {
            // Read without re-locking: NSLock is not re-entrant.
            let now = wallNowMs()
            let live = record.kickedUntil.filter { $0.value > now }
            record.kickedUntil = live.merging(
                [normalized: now + PartyLimits.kickBlockMs], uniquingKeysWith: { _, new in new })
            saveLocked()
        }
    }

    public func isKickedOut(of code: String) -> Bool {
        recentKicks()[PartyCode.normalize(code)] != nil
    }

    private func saveLocked() {
        try? files.save(record, to: fileName)
    }
}

extension NSLock {
    fileprivate func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
