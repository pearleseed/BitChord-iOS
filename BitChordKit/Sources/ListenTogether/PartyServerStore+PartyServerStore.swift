import BitChordCore
import Foundation

// MARK: - Persistence

/// Party server configs live here — not in `AppSettings`, which holds only audio/playback/
/// appearance preferences on both platforms. (Ports the `SharedPreferences` half of
/// `ListenTogether`: server URL, nickname, device id, membership destination, kick ledger.)
public final class PartyServerStore: @unchecked Sendable {
    private struct Record: Codable {
        var customServer: String = ""
        var nickname: String = ""
        var deviceId: String?
        var partyCode: String?
        var partyServer: String?
        var partyToken: String? // Legacy input only.
        var kickedUntil: [String: Int64] = [:]
    }

    let vault: PartyMembershipVault
    private let files: JSONFileStore
    private let fileName = "party-server.json"
    private let lock = NSLock()
    private var record: Record
    public let defaultServer: String
    private let wallNowMs: () -> Int64

    public init(
        files: JSONFileStore,
        defaultServer: String,
        credentials: any CredentialStoring = KeychainStore(),
        wallNowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.files = files
        self.vault = PartyMembershipVault(credentials: credentials)
        self.defaultServer = defaultServer
        self.wallNowMs = wallNowMs
        self.record = (try? files.load(Record.self, from: fileName)) ?? Record()
        migrateLegacyMembership()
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

    private func migrateLegacyMembership() {
        guard let token = record.partyToken else { return }
        // Old builds could silently fall back to the default on create. With two
        // possible destinations, expire the slot locally without sending a bearer.
        if record.partyServer == nil {
            guard case .valid(let custom) = PartyServerConfig.parseAndNormalizeServerUrl(record.customServer),
                case .valid(let standard) = PartyServerConfig.parseAndNormalizeServerUrl(defaultServer),
                custom.isEmpty || standard.isEmpty || custom == standard
            else {
                clearMembership()
                return
            }
            record.partyServer = custom.isEmpty ? standard : custom
        }
        guard let server = record.partyServer, !server.isEmpty,
            let code = record.partyCode, PartyCode.isValid(code), !token.isEmpty
        else {
            clearMembership()
            return
        }
        do {
            try vault.save(token, server: server, code: code)
            record.partyToken = nil
            saveLocked()
        } catch {
            // Keep the legacy input and its original destination for retry.
            return
        }
    }

    func saveMembership(server: String, code: String, token: String) {
        lock.withLock {
            if let oldServer = record.partyServer, let oldCode = record.partyCode,
                oldServer != server || oldCode != code
            {
                try? vault.remove(server: oldServer, code: oldCode)
            }
            record.partyToken = nil
            record.partyServer = server
            record.partyCode = code
            saveLocked()
            // If Keychain is locked the live slot remains in memory only.
            try? vault.save(token, server: server, code: code)
        }
    }

    public func clearMembership() {
        lock.withLock {
            if let server = record.partyServer, let code = record.partyCode {
                try? vault.remove(server: server, code: code)
            }
            record.partyServer = nil
            record.partyCode = nil
            record.partyToken = nil
            saveLocked()
        }
    }

    func savedMembership() -> (server: String, code: String, token: String)? {
        lock.withLock {
            guard record.partyToken == nil, let server = record.partyServer,
                let code = record.partyCode, PartyCode.isValid(code),
                let token = try? vault.load(server: server, code: code), !token.isEmpty
            else { return nil }
            return (server, code, token)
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
