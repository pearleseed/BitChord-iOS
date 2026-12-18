import Foundation

extension AppSettings {
    // MARK: WebDAV & SMB

    public internal(set) var webdavUrl: String {
        get { integrations.webdavUrl }
        set { integrations.webdavUrl = newValue }
    }
    public internal(set) var webdavUsername: String {
        get { integrations.webdavUsername }
        set { integrations.webdavUsername = newValue }
    }
    public internal(set) var webdavPassword: String {
        get { readCredential(.webdavPassword) }
        set { writeCredential(.webdavPassword, newValue) }
    }
    public internal(set) var smbHost: String {
        get { integrations.smbHost }
        set { integrations.smbHost = newValue }
    }
    public internal(set) var smbShare: String {
        get { integrations.smbShare }
        set { integrations.smbShare = newValue }
    }
    public internal(set) var smbBasePath: String {
        get { integrations.smbBasePath }
        set { integrations.smbBasePath = newValue }
    }
    public internal(set) var smbUsername: String {
        get { integrations.smbUsername }
        set { integrations.smbUsername = newValue }
    }
    public internal(set) var smbPassword: String {
        get { readCredential(.smbPassword) }
        set { writeCredential(.smbPassword, newValue) }
    }

    public var isWebDAVConfigured: Bool { !webdavUrl.isEmpty }
    public var isSMBConfigured: Bool { !smbHost.isEmpty && !smbShare.isEmpty }

    public func configureWebDAV(url: String, username: String, password: String) {
        webdavUrl = Self.trimTrailingSlashes(url.trimmingCharacters(in: .whitespacesAndNewlines))
        webdavUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        webdavPassword = password
    }

    public func clearWebDAV() {
        configureWebDAV(url: "", username: "", password: "")
    }

    public func configureSMB(host: String, share: String, basePath: String, username: String, password: String) {
        smbHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        smbShare = Self.trimSlashes(share.trimmingCharacters(in: .whitespacesAndNewlines))
        smbBasePath = Self.trimSlashes(basePath.trimmingCharacters(in: .whitespacesAndNewlines))
        smbUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        smbPassword = password
    }

    public func clearSMB() {
        configureSMB(host: "", share: "", basePath: "", username: "", password: "")
    }

    // MARK: PaxSenix

    public internal(set) var paxSenixApiKey: String {
        get { readCredential(.paxSenixApiKey) }
        set { writeCredential(.paxSenixApiKey, newValue) }
    }

    public func setPaxSenixApiKey(_ value: String) {
        paxSenixApiKey = Self.normalizedPaxSenixKey(value)
    }
}
