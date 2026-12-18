import Foundation

extension AppSettings {
    // MARK: Version tracking & backups

    public func consumeVersionUpdate(currentVersionCode: Int) -> Bool {
        guard isVersionUpdate(currentVersionCode: currentVersionCode) else { return false }
        recordVersionCode(currentVersionCode)
        return true
    }

    public func isVersionUpdate(currentVersionCode: Int) -> Bool {
        (io.defaults.object(forKey: Key.lastVersionCode.rawValue) as? NSNumber)?.intValue != currentVersionCode
    }

    public func recordVersionCode(_ currentVersionCode: Int) {
        io.defaults.set(currentVersionCode, forKey: Key.lastVersionCode.rawValue)
    }

    nonisolated public static var backupKeys: [String] {
        Key.allCases.filter { !$0.isDeviceLocal }.map(\.rawValue)
    }

    nonisolated public static var allStorageKeys: [String] {
        Key.allCases.map(\.rawValue)
    }

    public func exportPrefs() -> [String: SettingValue] {
        var out: [String: SettingValue] = [:]
        for key in Key.allCases where !key.isDeviceLocal {
            guard let object = io.defaults.object(forKey: key.rawValue),
                let value = SettingValue(defaultsObject: object, kind: key.kind)
            else { continue }
            out[key.rawValue] = value
        }
        return out
    }

    @discardableResult
    public func importPrefs(_ values: [String: SettingValue]) -> Int {
        for key in Key.allCases where !key.isDeviceLocal {
            io.defaults.removeObject(forKey: key.rawValue)
        }
        var applied = 0
        for (name, value) in values {
            guard let key = Key(rawValue: name), !key.isDeviceLocal else { continue }
            let restored =
                key == .pinnedPlaylists
                ? value.stringSetValue.map { $0.sorted().prefix(Self.maxPinnedPlaylists).joined(separator: ",") }
                : nil
            guard let object = restored ?? value.defaultsObject(as: key.kind) else { continue }
            io.defaults.set(object, forKey: name)
            applied += 1
        }
        readAll()
        onImportPrefs?()
        return applied
    }
}
