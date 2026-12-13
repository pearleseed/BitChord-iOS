import CryptoKit
import Foundation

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

    /// Bind rows while the response still belongs to the requesting profile. Only copy branches
    /// containing an upload. The annotation isn't a JSON field a server can supply.
    mutating func tagging(_ root: InnerTubeJSON) -> InnerTubeJSON {
        guard account != nil else { return root }
        return annotated(root) ?? root
    }

    private mutating func annotated(_ node: InnerTubeJSON) -> InnerTubeJSON? {
        switch node {
        case .object(var object):
            if let account, let row = object["musicResponsiveListItemRenderer"], var renderer = row.objectValue,
                let id = InnerTubeParser.trackID(row)
            {
                if InnerTubeParser.isPrivateUpload(row) { mark(id) }
                if contains(videoID: id, account: account) {
                    renderer.privateUploadOwner = owner
                    object["musicResponsiveListItemRenderer"] = .object(renderer)
                    return .object(object)
                }
                return nil
            }
            var changed = false
            for index in object.values.indices {
                if let replacement = annotated(object.values[index]) {
                    object.values[index] = replacement
                    changed = true
                }
            }
            return changed ? .object(object) : nil
        case .array(var array):
            var changed = false
            for index in array.indices {
                if let replacement = annotated(array[index]) {
                    array[index] = replacement
                    changed = true
                }
            }
            return changed ? .array(array) : nil
        default: return nil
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
