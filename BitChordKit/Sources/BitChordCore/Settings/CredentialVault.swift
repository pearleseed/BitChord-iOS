import Foundation
import os

/// Lazy, thread-safe Keychain cache for `AppSettings` credentials.
///
/// Nothing is read from the Keychain during `AppSettings.init()`: each credential is loaded on
/// first access and cached in memory until written or invalidated.
public final class CredentialVault: Sendable {
    public let store: any CredentialStoring

    private struct State: Sendable {
        var cached: [String: String] = [:]
        var failed: Set<AppSettings.CredentialKey> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(store: any CredentialStoring) {
        self.store = store
    }

    func read(_ key: AppSettings.CredentialKey) -> String {
        if let hit = state.withLock({ $0.cached[key.rawValue] }) {
            return hit
        }
        do {
            let value = try store.string(forKey: key.rawValue) ?? ""
            state.withLock {
                $0.cached[key.rawValue] = value
                $0.failed.remove(key)
            }
            return value
        } catch {
            _ = state.withLock {
                $0.failed.insert(key)
            }
            DebugLog.w("BitChordCore", "Couldn't read credential \(key.rawValue)", error: error)
            return ""
        }
    }

    func write(_ value: String, for key: AppSettings.CredentialKey) {
        do {
            try store.setString(value, forKey: key.rawValue)
            state.withLock {
                $0.cached[key.rawValue] = value
                $0.failed.remove(key)
            }
        } catch {
            DebugLog.e("BitChordCore", "Couldn't store credential \(key.rawValue)", error: error)
        }
    }

    public func readRaw(_ rawKey: String) -> String {
        if let hit = state.withLock({ $0.cached[rawKey] }) {
            return hit
        }
        do {
            let value = try store.string(forKey: rawKey) ?? ""
            state.withLock { $0.cached[rawKey] = value }
            return value
        } catch {
            DebugLog.w("BitChordCore", "Couldn't read credential \(rawKey)", error: error)
            return ""
        }
    }

    public func writeRaw(_ value: String, forRawKey rawKey: String) {
        do {
            try store.setString(value, forKey: rawKey)
            state.withLock { $0.cached[rawKey] = value }
        } catch {
            DebugLog.e("BitChordCore", "Couldn't store credential \(rawKey)", error: error)
        }
    }

    func hasFailed(_ key: AppSettings.CredentialKey) -> Bool {
        state.withLock { $0.failed.contains(key) }
    }

    public func invalidateAll() {
        state.withLock {
            $0.cached.removeAll()
            $0.failed.removeAll()
        }
    }
}
