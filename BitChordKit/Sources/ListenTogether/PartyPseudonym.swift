import BitChordCore
import CryptoKit
import Foundation
import os

enum PartyPseudonym {
    static func derive(secret: String, server: String, subject: String) -> String {
        // Kotlin String.length counts UTF-16 code units, even though the MAC uses UTF-8.
        let message = ["bit-chord/party-pseudonym/v1", canonical(server), subject]
            .map { "\($0.utf16.count):\($0)" }.joined()
        let key = SymmetricKey(data: Data(secret.utf8))
        return HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func canonical(_ raw: String) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: base), let scheme = url.scheme?.lowercased(),
            let host = url.host?.lowercased()
        else { return base.lowercased() }
        var authority = "\(scheme)://\(host)"
        if let port = url.port, !(scheme == "https" && port == 443 || scheme == "http" && port == 80) {
            authority += ":\(port)"
        }
        var path = url.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        return authority + path
    }

    private static let keyLock = OSAllocatedUnfairLock()

    static func secret(in credentials: any CredentialStoring) throws -> String {
        try keyLock.withLock {
            let key = "party.pseudonym.v1"
            if let existing = try credentials.string(forKey: key), !existing.isEmpty { return existing }
            let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
            try credentials.setString(secret, forKey: key)
            guard try credentials.string(forKey: key) == secret else { throw CocoaError(.fileWriteUnknown) }
            return secret
        }
    }
}

extension PartyIdentity {
    func scoped(to server: String, credentials: any CredentialStoring) throws -> Self {
        let secret = try PartyPseudonym.secret(in: credentials)
        return Self(
            userId: PartyPseudonym.derive(secret: secret, server: server, subject: "user:\(userId)"),
            deviceId: PartyPseudonym.derive(secret: secret, server: server, subject: "device:\(deviceId)"),
            displayName: displayName, avatarUrl: avatarUrl)
    }
}
