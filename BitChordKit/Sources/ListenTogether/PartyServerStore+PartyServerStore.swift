import BitChordCore
import Foundation
import os

// MARK: - Persistence

/// Party server configs live here — not in `AppSettings`, which holds only audio/playback/
/// appearance preferences on both platforms. (Ports the `SharedPreferences` half of
/// `ListenTogether`: server URL, nickname, device id, membership destination, kick ledger.)
public final class PartyServerStore: Sendable {
    private struct Slot: Codable, Hashable, Sendable {
        let server: String
        let code: String
    }

    private struct Record: Codable, Sendable {
        var customServer: String = ""
        var nickname: String = ""
        var deviceId: String?
        var pendingRemoval: Set<Slot>?
        var partyCode: String?
        var partyServer: String?
        var partyToken: String? // Legacy input only.
        var kickedUntil: [String: Int64] = [:]
    }

    let vault: PartyMembershipVault
    private let files: JSONFileStore
    private let fileName = "party-server.json"
    private let state: OSAllocatedUnfairLock<Record>
    private let ioLock = OSAllocatedUnfairLock<Void>()
    public let defaultServer: String
    private let wallNowMs: @Sendable () -> Int64

    public init(
        files: JSONFileStore,
        defaultServer: String,
        credentials: any CredentialStoring = KeychainStore(),
        wallNowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.files = files
        self.vault = PartyMembershipVault(credentials: credentials)
        self.defaultServer = defaultServer
        self.wallNowMs = wallNowMs
        var initial = (try? files.load(Record.self, from: fileName)) ?? Record()
        // Normalize a saved address once, so an upgrade that tightens validation
        // cannot wedge the install on its own stored preference.
        if case .valid(let url) = PartyServerConfig.parseAndNormalizeServerUrl(initial.customServer) {
            initial.customServer = url
        } else {
            initial.customServer = ""
        }
        self.state = OSAllocatedUnfairLock(initialState: initial)
        if initial.pendingRemoval != nil { flushToDisk() }
        migrateLegacyMembership()
    }

    public static func standard(defaultServer: String) -> PartyServerStore {
        PartyServerStore(files: .applicationSupport("ListenTogether"), defaultServer: defaultServer)
    }

    public var customServer: String {
        state.withLock { $0.customServer }
    }

    public func setCustomServer(_ normalizedUrl: String) {
        state.withLock { $0.customServer = normalizedUrl }
        flushToDisk()
    }

    public var nickname: String {
        state.withLock { $0.nickname }
    }

    public func setNickname(_ value: String) {
        let cleaned = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        state.withLock { $0.nickname = cleaned }
        flushToDisk()
    }

    /// This install's identity to the party, independent of who is signed in: it has to
    /// survive sign-outs, account switches and process death (so a rejoin reclaims a slot
    /// instead of taking a sixth), and must not survive an uninstall.
    public var deviceId: String {
        let (id, created) = state.withLock { record -> (String, Bool) in
            if let id = record.deviceId { return (id, false) }
            let id = UUID().uuidString
            record.deviceId = id
            return (id, true)
        }
        if created { flushToDisk() }
        return id
    }

    private func migrateLegacyMembership() {
        let snapshot = state.withLock { $0 }
        guard let token = snapshot.partyToken else { return }
        var resolvedServer = snapshot.partyServer
        // Old builds could silently fall back to the default on create. With two
        // possible destinations, expire the slot locally without sending a bearer.
        if resolvedServer == nil {
            guard case .valid(let custom) = PartyServerConfig.parseAndNormalizeServerUrl(snapshot.customServer),
                case .valid(let standard) = PartyServerConfig.parseAndNormalizeServerUrl(defaultServer),
                custom.isEmpty || standard.isEmpty || custom == standard
            else {
                clearMembership()
                return
            }
            let selected = custom.isEmpty ? standard : custom
            resolvedServer = selected
            state.withLock { $0.partyServer = selected }
        }
        guard let server = resolvedServer, !server.isEmpty,
            let code = snapshot.partyCode, PartyCode.isValid(code), !token.isEmpty
        else {
            clearMembership()
            return
        }
        do {
            try ioLock.withLock { try vault.save(token, server: server, code: code) }
            state.withLock { $0.partyToken = nil }
            flushToDisk()
        } catch {
            // Keep the legacy input and its original destination for retry.
            return
        }
    }

    private static func retireSlotLocked(_ record: inout Record) {
        if let server = record.partyServer, let code = record.partyCode {
            var pending = record.pendingRemoval ?? []
            pending.insert(Slot(server: server, code: code))
            record.pendingRemoval = pending
        }
        record.partyServer = nil
        record.partyCode = nil
        record.partyToken = nil
    }

    func saveMembership(server: String, code: String, token: String) {
        let slot = Slot(server: server, code: code)
        state.withLock { Self.retireSlotLocked(&$0) }
        do {
            try ioLock.withLock { try vault.save(token, server: server, code: code) }
            state.withLock { record in
                record.pendingRemoval?.remove(slot)
                record.partyServer = server
                record.partyCode = code
            }
        } catch {
            // A failed read-back may still have left a key. Never restore it.
            state.withLock { record in
                record.pendingRemoval = (record.pendingRemoval ?? []).union([slot])
            }
        }
        flushToDisk()
    }

    public func clearMembership() {
        state.withLock { Self.retireSlotLocked(&$0) }
        flushToDisk()
    }

    func savedMembership() -> (server: String, code: String, token: String)? {
        let coords = state.withLock { record -> (server: String, code: String)? in
            guard record.partyToken == nil, let server = record.partyServer,
                let code = record.partyCode, PartyCode.isValid(code)
            else { return nil }
            return (server, code)
        }
        guard let coords else { return nil }
        return ioLock.withLock {
            guard let token = try? vault.load(server: coords.server, code: coords.code), !token.isEmpty else {
                return nil
            }
            return (coords.server, coords.code, token)
        }
    }

    /// Parties this device was removed from, as code → lapse epoch ms, pruned on every read.
    /// Held here rather than on the server, which forgets a party minutes after it empties.
    public func recentKicks() -> [String: Int64] {
        let now = wallNowMs()
        let (live, changed) = state.withLock { record -> ([String: Int64], Bool) in
            let live = record.kickedUntil.filter { $0.value > now }
            let changed = live.count != record.kickedUntil.count
            if changed { record.kickedUntil = live }
            return (live, changed)
        }
        if changed { flushToDisk() }
        return live
    }

    public func recordKick(code: String) {
        let normalized = PartyCode.normalize(code)
        guard !normalized.isEmpty else { return }
        let now = wallNowMs()
        state.withLock { record in
            let live = record.kickedUntil.filter { $0.value > now }
            record.kickedUntil = live.merging(
                [normalized: now + PartyLimits.kickBlockMs], uniquingKeysWith: { _, new in new })
        }
        flushToDisk()
    }

    public func isKickedOut(of code: String) -> Bool {
        recentKicks()[PartyCode.normalize(code)] != nil
    }

    private func flushToDisk() {
        ioLock.withLock {
            let pending = state.withLock { $0.pendingRemoval }
            if let pending {
                let remaining = pending.filter { slot in
                    do {
                        try vault.remove(server: slot.server, code: slot.code)
                        return false
                    } catch { return true }
                }
                state.withLock { record in
                    if let current = record.pendingRemoval {
                        record.pendingRemoval = current.subtracting(pending.subtracting(remaining))
                        if record.pendingRemoval?.isEmpty == true { record.pendingRemoval = nil }
                    }
                }
            }
            let snapshot = state.withLock { $0 }
            try? files.save(snapshot, to: fileName)
        }
    }
}
