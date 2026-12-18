import CryptoKit
import Foundation

/// Private-upload ownership snapshot produced alongside an InnerTube response, decoupled from
/// the generic `InnerTubeJSONObject` DOM.
public struct PrivateUploadContext: Hashable, Sendable {
    public let owner: String?
    public let videoIDs: Set<String>

    public static let empty = PrivateUploadContext(owner: nil, videoIDs: [])

    public init(owner: String?, videoIDs: Set<String>) {
        self.owner = owner
        self.videoIDs = videoIDs
    }

    public func owner(for videoId: String, isUploadRow: Bool) -> String? {
        if let owner, videoIDs.contains(videoId) {
            return owner
        }
        return isUploadRow ? "" : nil
    }
}

/// Lives on the client actor. A replacement login gets a new index even if it uses the same cookie.
struct PrivateUploadIndex {
    let account: String?
    let owner: String?
    private var ids = Set<String>()

    init(account: String? = nil) {
        self.account = account
        owner = account.map { Data(SHA256.hash(data: Data($0.utf8))).base64EncodedString() }
    }

    mutating func mark(_ id: String) {
        guard owner != nil, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        ids.insert(id)
    }

    func contains(videoID: String, account: String) -> Bool {
        self.account == account && ids.contains(videoID)
    }

    /// Scans `root` read-only while the response still belongs to the requesting profile and returns
    /// an immutable ownership context (zero tree cloning).
    mutating func recordAndContext(in root: InnerTubeJSON) -> PrivateUploadContext {
        guard account != nil, let owner else { return .empty }
        scan(root)
        return ids.isEmpty ? .empty : PrivateUploadContext(owner: owner, videoIDs: ids)
    }

    private mutating func scan(_ node: InnerTubeJSON) {
        switch node {
        case .object(let object):
            if let row = object["musicResponsiveListItemRenderer"],
                let id = InnerTubeParser.trackID(row),
                InnerTubeParser.isPrivateUpload(row)
            {
                mark(id)
            }
            for value in object.values {
                scan(value)
            }
        case .array(let array):
            for value in array {
                scan(value)
            }
        default:
            break
        }
    }
}

extension InnerTubeParser {
    static func trackID(_ row: InnerTubeJSON) -> String? {
        row.o("playlistItemData").s("videoId") ?? watchEndpoint(row).s("videoId")
    }

    private static func watchEndpoint(_ row: InnerTubeJSON) -> InnerTubeJSON? {
        row.o("overlay").o("musicItemThumbnailOverlayRenderer").o("content")
            .o("musicPlayButtonRenderer").o("playNavigationEndpoint").o("watchEndpoint")
    }

    static func isPrivateUpload(_ row: InnerTubeJSON) -> Bool {
        let type = watchEndpoint(row).o("watchEndpointMusicSupportedConfigs")
            .o("watchEndpointMusicConfig").s("musicVideoType")
        return type == "MUSIC_VIDEO_TYPE_PRIVATELY_OWNED_TRACK"
            || !collectRenderers(row.o("menu"), "musicDeletePrivatelyOwnedEntityCommand").isEmpty
    }
}

extension InnerTubeClient {
    public func playbackIdentity() async -> (identity: InnerTubeRequestIdentity, listener: String?, owner: String?) {
        let identity = await requestIdentity()
        return (identity, uploads.account, uploads.owner)
    }
}
