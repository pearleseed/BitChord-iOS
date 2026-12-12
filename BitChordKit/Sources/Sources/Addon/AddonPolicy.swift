import CryptoKit
import Foundation

/// Only normalized switches are persisted. A manifest advertising authentication can still
/// serve public tracks. An actual refusal stops further requests, including cached row URLs.
public struct AddonPolicy: Codable, Hashable, Sendable {
    public internal(set) var allowDownloads = true
    public internal(set) var checkValidLossless = false
    public internal(set) var bitchordAuth = false
    public internal(set) var accessDenied = false

    init() {}

    // An add-on URL can contain a credential. Never copy it into a checkpoint.
    static func digest(_ base: String) -> Data {
        Data(SHA256.hash(data: Data(AddonClient.normalizeBase(base).utf8)))
    }

    init(_ container: KeyedDecodingContainer<AnyCodingKey>) {
        func flag(_ key: String) -> Bool? {
            guard let value = container.json(key)?.queryValue else { return nil }
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "on": return true
            case "false", "no", "off": return false
            default: return Double(value).map { $0 != 0 }
            }
        }
        allowDownloads = flag("allowDownloads") ?? true
        checkValidLossless = flag("checkValidLossless") ?? false
        bitchordAuth = flag("bitchordAuth") ?? false
    }

    /// MusicSource only takes a quality tier. Scope the purpose to this lookup and its child
    /// tasks so a manifest learned while resolving a download gates even its first search.
    @TaskLocal static var downloading = false

    func permits(_ environment: SourceEnvironment, download: Bool) -> Bool {
        !accessDenied && (!download || allowDownloads)
            && (!checkValidLossless || environment.verifiedLosslessOutput() == true)
    }
}
