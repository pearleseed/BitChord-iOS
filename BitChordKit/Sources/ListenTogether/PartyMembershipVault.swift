import BitChordCore
import Foundation

struct PartyMembershipVault {
    let credentials: any CredentialStoring

    private func key(_ server: String, _ code: String) -> String {
        "party.membership.\(server.utf8.count):\(server):\(code)"
    }

    func load(server: String, code: String) throws -> String? {
        try credentials.string(forKey: key(server, code))
    }

    func save(_ token: String, server: String, code: String) throws {
        try credentials.setString(token, forKey: key(server, code))
        guard try load(server: server, code: code) == token else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func remove(server: String, code: String) throws {
        try credentials.removeValue(forKey: key(server, code))
    }
}
