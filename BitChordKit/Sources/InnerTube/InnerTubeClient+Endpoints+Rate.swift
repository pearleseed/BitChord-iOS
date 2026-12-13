import BitChordCore
import Foundation

extension InnerTubeClient {

    // MARK: - Writes
    //
    // Everything below changes something on the account, so all of it needs the session cookie
    // postMusic already signs with. None of it needs a new credential or a different client — the
    // same WEB_REMIX identity that reads the library is the one allowed to edit it.

    /// Thumbs up / down / neither, for `videoId`.
    ///
    /// The response is inspected rather than discarded: Innertube answers a refused write with HTTP
    /// 200 and an `error` object in the body, so the status line alone will happily report a rating
    /// that never happened.
    public func rate(videoId: String, status: LikeStatus) async throws {
        try requireSession()
        let endpoint: String
        switch status {
        case .like: endpoint = "like/like"
        case .dislike: endpoint = "like/dislike"
        case .indifferent: endpoint = "like/removelike"
        }
        let response = try await postMusic(
            endpoint, body: InnerTubeJSONObject(["target": ["videoId": .string(videoId)]]))
        try Self.throwIfRefused(response, what: "the rating")
        // YouTube states what it did in the toast it would have shown — the difference between "the
        // call was made" and "the call did something".
        DebugLog.d(Self.log, "\(endpoint) \(videoId) -> \(response.findString("text") ?? "no confirmation")")
    }

    /// Saves an album or playlist to the library, or takes it back out.
    ///
    /// The same endpoints ``rate(videoId:status:)`` uses, aimed at a playlist: a saved album *is* a
    /// liked one. `playlistId` is the id the page itself named (``LibraryState/playlistId``), not its
    /// browse id. No dislike half: nothing in YouTube Music reads a disliked release.
    public func ratePlaylist(playlistId: String, saved: Bool) async throws {
        try requireSession()
        let endpoint = saved ? "like/like" : "like/removelike"
        let response = try await postMusic(
            endpoint, body: InnerTubeJSONObject(["target": ["playlistId": .string(playlistId)]]))
        try Self.throwIfRefused(response, what: "the change")
        DebugLog.d(Self.log, "\(endpoint) \(playlistId) -> \(response.findString("text") ?? "no confirmation")")
    }

    /// Subscribes to an artist's channel, or unsubscribes. A subscription is a YouTube-wide
    /// relationship addressed by the `UC…` channel id the page's subscribe button named.
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try requireSession()
        let endpoint = subscribed ? "subscription/subscribe" : "subscription/unsubscribe"
        let response = try await postMusic(endpoint, body: InnerTubeJSONObject(["channelIds": [.string(channelId)]]))
        try Self.throwIfRefused(response, what: "the change")
        DebugLog.d(Self.log, "\(endpoint) \(channelId) -> \(response.findString("text") ?? "no confirmation")")
    }

    /// Adds or removes a track from the library, using a token minted by YouTube for exactly that
    /// transition (see ``SongMenu``). There is no video-id form of this call; the token *is* the
    /// request.
    public func sendFeedback(token: String) async throws {
        try await sendFeedback(token: token, historyGeneration: nil)
    }

    func sendFeedback(token: String, historyGeneration: Int?) async throws {
        try requireSession()
        let response = try await postMusic(
            "feedback", body: InnerTubeJSONObject(["feedbackTokens": [.string(token)]]),
            expectedGeneration: historyGeneration)
        try Self.throwIfRefused(response, what: "the change")
        if historyGeneration != nil, response.a("feedbackResponses")?.map({ $0.s("isProcessed") }) != ["true"] {
            throw InnerTubeError.refused("YouTube Music did not confirm the history change")
        }
        // The token was minted when the song menu opened, so by the time it is tapped it can have
        // expired or been used already. YouTube still answers 200, and says so per token.
        if response.a("feedbackResponses")?.contains(where: { $0.s("isProcessed") == "false" }) == true {
            throw InnerTubeError.refused("YouTube Music refused the change: the library token was not accepted")
        }
    }

    /// Creates a playlist and returns its id. `videoIds` seeds it in the same request — "add to a
    /// new playlist" in one round trip rather than a create followed by an edit that could
    /// half-succeed.
    public func createPlaylist(
        title: String,
        privacy: PlaylistPrivacy,
        description: String? = nil,
        videoIds: [String] = []
    ) async throws -> String {
        try requireSession()
        var body = InnerTubeJSONObject([
            "title": .string(title),
            "description": .string(description ?? ""),
            "privacyStatus": .string(privacy.apiValue)
        ])
        if !videoIds.isEmpty { body["videoIds"] = .array(videoIds.map(InnerTubeJSON.string)) }
        let response = try await postMusic("playlist/create", body: body)
        // Normally a bare top-level id; occasionally only inside the command that would navigate the
        // web client to the new page, so fall back to finding it by name.
        guard let id = response.s("playlistId") ?? response.findString("playlistId") else {
            throw InnerTubeError.missingData("playlist created but no id came back")
        }
        return id
    }

    public func deletePlaylist(playlistId: String) async throws {
        try requireSession()
        _ = try await postMusic(
            "playlist/delete", body: InnerTubeJSONObject(["playlistId": .string(playlistId.removingPrefix("VL"))]))
    }

    /// One or more edits to a playlist, applied together.
    ///
    /// The endpoint answers a status other than `STATUS_SUCCEEDED` rather than an HTTP error when it
    /// refuses — a playlist the account merely saved rather than owns is the usual reason — so the
    /// body is checked as well as the status line.
    private func editPlaylist(_ playlistId: String, actions: [InnerTubeJSON]) async throws -> InnerTubeJSON {
        try requireSession()
        let response = try await postMusic(
            "browse/edit_playlist",
            body: InnerTubeJSONObject([
                // The edit endpoint takes the raw id; `VL` is the browse prefix.
                "playlistId": .string(playlistId.removingPrefix("VL")),
                "actions": .array(actions)
            ]))
        if let status = response.s("status"), status != "STATUS_SUCCEEDED" {
            throw InnerTubeError.refused("YouTube Music refused the edit (\(status))")
        }
        try Self.throwIfRefused(response, what: "the edit")
        return response
    }

    /// Adds tracks to a playlist, and reports the per-entry id each one landed under — video id to
    /// set-video-id, for the tracks the response named.
    ///
    /// Worth reading: a set-video-id is minted by this call, and it is what a later removal has to
    /// be expressed in. Absences are normal — the add still happened; only the id for undoing it is
    /// unknown.
    @discardableResult
    public func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        let response = try await editPlaylist(
            playlistId,
            actions: videoIds.map {
                ["action": "ACTION_ADD_VIDEO", "addedVideoId": .string($0)]
            })
        var added: [String: String] = [:]
        for result in response.a("playlistEditResults") ?? [] {
            guard let data = result.o("playlistEditVideoAddedResultData"),
                let videoId = data.s("videoId"), let setVideoId = data.s("setVideoId")
            else { continue }
            added[videoId] = setVideoId
        }
        return added
    }

    /// Removes entries from a playlist. Keyed by set-video-id as well as video id: the same track
    /// added twice is two entries, and only the pair says which of them to drop.
    public func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        _ = try await editPlaylist(
            playlistId,
            actions: entries.map {
                [
                    "action": "ACTION_REMOVE_VIDEO", "setVideoId": .string($0.setVideoId),
                    "removedVideoId": .string($0.videoId)
                ]
            })
    }

    public func renamePlaylist(playlistId: String, title: String) async throws {
        _ = try await editPlaylist(
            playlistId, actions: [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": .string(title)]])
    }

    /// Moves one playlist entry (`setVideoId`) immediately before `beforeSetVideoId`, or to the end
    /// when `beforeSetVideoId` is nil.
    public func movePlaylistItem(playlistId: String, setVideoId: String, beforeSetVideoId: String?) async throws {
        var action = InnerTubeJSONObject([
            "action": "ACTION_MOVE_VIDEO_BEFORE",
            "setVideoId": .string(setVideoId)
        ])
        if let beforeSetVideoId {
            action["movedSetVideoIdSuccessor"] = .string(beforeSetVideoId)
        }
        _ = try await editPlaylist(playlistId, actions: [.object(action)])
    }

    private static func throwIfRefused(_ response: InnerTubeJSON, what: String) throws {
        guard let error = response["error"] else { return }
        let message = error.s("message") ?? String(repairingUTF8: error.serialized())
        throw InnerTubeError.refused("YouTube Music refused \(what): \(message)")
    }
}

/// One entry of a playlist, as a removal has to name it — see ``Song/setVideoId``.
public struct PlaylistEntryRef: Hashable, Sendable {
    public var setVideoId: String
    public var videoId: String

    public init(setVideoId: String, videoId: String) {
        self.setVideoId = setVideoId
        self.videoId = videoId
    }
}
