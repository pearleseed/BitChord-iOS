import Foundation

enum L10n {
    /// Looks a key up in the app's string catalog, honouring the in-app language override.
    static func tr(_ key: String, fallback: String = "") -> String {
        NSLocalizedString(key, tableName: "Localizable", bundle: LanguageBundle.current, value: fallback, comment: "")
    }

    static var spicyLyricsSourceDetail: String {
        tr("spicy_lyrics_source_detail", fallback: "Community timing and lyrics through your app's backend")
    }

    static var lyricsAttributionUnknown: String {
        tr("lyrics_attribution_unknown", fallback: "Unknown source")
    }

    static func lyricsAttributionUploader(_ name: String) -> String {
        String(format: tr("lyrics_attribution_uploader", fallback: "Uploaded by %@"), name)
    }

    static func lyricsAttributionMaker(_ name: String) -> String {
        String(format: tr("lyrics_attribution_maker", fallback: "Made by %@"), name)
    }

    static var autoDownloadLikedSongs: String {
        tr("auto_download_liked_songs", fallback: "Auto-download liked songs")
    }

    static var autoDownloadLikedSongsSubtitle: String {
        tr("auto_download_liked_songs_subtitle", fallback: "Keep songs you like downloaded for offline playback")
    }

    static var autoSyncSavedPlaylists: String {
        tr("auto_sync_saved_playlists", fallback: "Auto-sync saved playlists")
    }

    static var autoSyncSavedPlaylistsSubtitle: String {
        tr("auto_sync_saved_playlists_subtitle", fallback: "Download new songs added to downloaded playlists")
    }

    static var syncSavedLists: String {
        tr("sync_saved_lists", fallback: "Sync downloads")
    }

    static var localFavorites: String {
        tr("local_favorites", fallback: "Local Favorites")
    }

    static var addToLocalFavorites: String {
        tr("add_to_local_favorites", fallback: "Add to Local Favorites")
    }

    static var removeFromLocalFavorites: String {
        tr("remove_from_local_favorites", fallback: "Remove from Local Favorites")
    }

    static var offlinePlaylists: String {
        tr("offline_playlists", fallback: "Offline playlists")
    }

    static var addToOfflinePlaylist: String {
        tr("add_to_offline_playlist", fallback: "Add to offline playlist")
    }

    static var savedOnThisDevice: String {
        tr("saved_on_this_device", fallback: "Saved on this device")
    }

    static func playlistCount(_ count: Int) -> String {
        String(
            format: tr("playlist_count", fallback: count == 1 ? "%1$lld playlist" : "%1$lld playlists"),
            locale: LanguageBundle.locale, count)
    }

    static var editOrder: String { tr("edit_order", fallback: "Edit order") }
    static var saving: String { tr("saving", fallback: "Saving…") }
    static var playlistOrderSaved: String { tr("playlist_order_saved", fallback: "Playlist order saved") }
    static var playlistOrderSaveFailed: String {
        tr("playlist_order_save_failed", fallback: "Couldn’t save playlist order")
    }
    static var playlistOrderChanged: String {
        tr(
            "playlist_order_changed",
            fallback: "This playlist changed while editing. Cancel and reopen to save changes.")
    }
    static var playlistOrderLoadingAll: String { tr("playlist_order_loading_all", fallback: "Loading…") }
    static var playlistOrderNoChanges: String {
        tr("playlist_order_no_changes", fallback: "Drag songs to reorder")
    }

    static func playlistOrderMovesCount(_ count: Int) -> String {
        String(
            format: tr("playlist_order_moves_count", fallback: count == 1 ? "%1$lld move" : "%1$lld moves"),
            locale: LanguageBundle.locale, count)
    }

    static var select: String { tr("select", fallback: "Select") }
    static var saveToPlaylist: String { tr("save_to_playlist", fallback: "Save to playlist") }
    static var onlinePlaylists: String { tr("online_playlists", fallback: "Online playlists") }
    static var noCompatibleOnlineTracks: String {
        tr("no_compatible_online_tracks", fallback: "No compatible tracks for YouTube Music")
    }
    static var noCompatibleLocalTracks: String {
        tr("no_compatible_local_tracks", fallback: "No downloaded or local tracks selected")
    }

    static func playlistSaveCounts(_ added: Int, _ skipped: Int, _ failed: Int) -> String {
        String(
            format: tr("playlist_save_counts", fallback: "%1$lld added · %2$lld skipped · %3$lld failed"),
            locale: LanguageBundle.locale, added, skipped, failed)
    }

    static func playlistDestinationLocalSummary(_ added: Int, _ skipped: Int, _ failed: Int) -> String {
        String(
            format: tr(
                "playlist_destination_local_summary",
                fallback: "On device: %1$lld added · %2$lld skipped · %3$lld failed"),
            locale: LanguageBundle.locale, added, skipped, failed)
    }

    static func playlistDestinationOnlineSummary(_ added: Int, _ skipped: Int, _ failed: Int) -> String {
        String(
            format: tr(
                "playlist_destination_online_summary",
                fallback: "YouTube Music: %1$lld added · %2$lld skipped · %3$lld failed"),
            locale: LanguageBundle.locale, added, skipped, failed)
    }
}
