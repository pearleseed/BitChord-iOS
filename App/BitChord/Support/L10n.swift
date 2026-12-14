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

    static var importedPlaylists: String {
        tr("imported_playlists", fallback: "Imported playlists")
    }

    static var importSpotifyPlaylist: String {
        tr("import_spotify_playlist", fallback: "Import from Spotify")
    }

    static var spotifyPublicPlaylistSubtitle: String {
        tr("spotify_public_playlist_subtitle", fallback: "Public playlist link")
    }

    static var spotifyPlaylistLinkPlaceholder: String {
        tr("spotify_playlist_link_placeholder", fallback: "https://open.spotify.com/playlist/…")
    }

    static var spotifyImportDescription: String {
        tr(
            "spotify_import_description",
            fallback:
                "Paste a public Spotify playlist link or spotify:playlist: URI to match its songs on YouTube Music.")
    }

    static var spotifyPreviewTracks: String {
        tr("spotify_preview_tracks", fallback: "Preview tracks")
    }

    static var spotifyLoadingPlaylist: String {
        tr("spotify_loading_playlist", fallback: "Loading Spotify playlist…")
    }

    static func spotifyMatchingTracks(_ count: Int) -> String {
        String(
            format: tr("spotify_matching_tracks", fallback: "Matching %1$lld songs…"),
            locale: LanguageBundle.locale, count)
    }

    static func spotifyMatchedSummary(_ matched: Int, _ ambiguous: Int, _ unmatched: Int) -> String {
        String(
            format: tr(
                "spotify_matched_summary",
                fallback: "%1$lld matched · %2$lld choose match · %3$lld unmatched"),
            locale: LanguageBundle.locale, matched, ambiguous, unmatched)
    }

    static var spotifyChooseMatch: String {
        tr("spotify_choose_match", fallback: "Choose match")
    }

    static var spotifyMatchConfirmed: String {
        tr("spotify_match_confirmed", fallback: "Matched")
    }

    static var spotifyMatchSkipped: String {
        tr("spotify_match_skipped", fallback: "Skipped")
    }

    static var spotifySkipTrack: String {
        tr("spotify_skip_track", fallback: "Skip track")
    }

    static var spotifyUnmatchedNoResults: String {
        tr("spotify_unmatched_no_results", fallback: "No YouTube Music results")
    }

    static var spotifyUnmatchedLowConfidence: String {
        tr("spotify_unmatched_low_confidence", fallback: "No close match found")
    }

    static var spotifyUnmatchedTimedOut: String {
        tr("spotify_unmatched_timed_out", fallback: "Lookup timed out")
    }

    static var spotifyUnmatchedFailed: String {
        tr("spotify_unmatched_failed", fallback: "Lookup failed")
    }

    static var spotifySaveDestination: String {
        tr("spotify_save_destination", fallback: "Save to")
    }

    static var spotifyDestinationLocal: String {
        tr("spotify_destination_local", fallback: "Local playlist")
    }

    static var spotifyDestinationLocalSubtitle: String {
        tr("spotify_destination_local_subtitle", fallback: "Saved on this device as catalogue references")
    }

    static var spotifyDestinationYoutubeNew: String {
        tr("spotify_destination_youtube_new", fallback: "New YouTube Music playlist")
    }

    static var spotifyDestinationYoutubeExisting: String {
        tr("spotify_destination_youtube_existing", fallback: "Existing owned playlist")
    }

    static func spotifyImportSaveCount(_ count: Int) -> String {
        String(
            format: tr("spotify_import_save_count", fallback: "Save %1$lld songs"),
            locale: LanguageBundle.locale, count)
    }

    static func spotifyImportedNotice(_ title: String, _ count: Int) -> String {
        String(
            format: tr("spotify_imported_notice", fallback: "Imported “%1$@” (%2$lld songs)"),
            locale: LanguageBundle.locale, title, count)
    }

    static var spotifyImportFailed: String {
        tr("spotify_import_failed", fallback: "Couldn’t save imported playlist")
    }

    static var spotifyNoConfirmedTracks: String {
        tr("spotify_no_confirmed_tracks", fallback: "Select at least one matched song to save.")
    }

    static var spotifyLoadingOwnedPlaylists: String {
        tr("spotify_loading_owned_playlists", fallback: "Checking owned playlists…")
    }

    static var spotifyNoOwnedPlaylists: String {
        tr("spotify_no_owned_playlists", fallback: "No owned YouTube playlists found")
    }

    static var spotifyLibrary: String {
        tr("spotify_library", fallback: "Spotify library")
    }

    static var connectSpotify: String {
        tr("connect_spotify", fallback: "Connect Spotify")
    }

    static var disconnectSpotify: String {
        tr("disconnect_spotify", fallback: "Disconnect Spotify")
    }

    static var spotifyConnectSubtitle: String {
        tr("spotify_connect_subtitle", fallback: "Browse your Liked Songs and playlists")
    }

    static var spotifyOAuthUnavailable: String {
        tr("spotify_oauth_unavailable", fallback: "Requires approved Spotify app credentials")
    }

    static var spotifyOAuthUnavailableFooter: String {
        tr(
            "spotify_oauth_unavailable_footer",
            fallback:
                "Live Spotify sign-in requires configured provider credentials. You can still import public Spotify playlists from Library."
        )
    }

    static var spotifyLibraryConnectedSubtitle: String {
        tr("spotify_library_connected_subtitle", fallback: "Liked Songs and playlists")
    }

    static func spotifyConnectedAs(_ name: String) -> String {
        String(
            format: tr("spotify_connected_as", fallback: "Connected as %@"),
            locale: LanguageBundle.locale, name)
    }

    static var spotifyLikedSongs: String {
        tr("spotify_liked_songs", fallback: "Liked Songs")
    }

    static var spotifyPlaylists: String {
        tr("spotify_playlists", fallback: "Spotify playlists")
    }

    static var spotifyBrowseLibrary: String {
        tr("spotify_browse_library", fallback: "Browse Spotify library")
    }

    static var spotifyConnecting: String {
        tr("spotify_connecting", fallback: "Connecting to Spotify…")
    }

    static var spotifyLoadMore: String {
        tr("spotify_load_more", fallback: "Load more")
    }

    static var spotifyUnavailableOnSource: String {
        tr("spotify_unavailable_on_source", fallback: "Unavailable on Spotify")
    }

    static var spotifyNoLikedSongs: String {
        tr("spotify_no_liked_songs", fallback: "No Liked Songs found")
    }

    static var spotifyNoPlaylists: String {
        tr("spotify_no_playlists", fallback: "No Spotify playlists found")
    }

    static var spotifySaveImportedPlaylist: String {
        tr("spotify_save_imported_playlist", fallback: "Save imported playlist")
    }

    static var spotifyLoadingTracks: String {
        tr("spotify_loading_tracks", fallback: "Loading Spotify tracks…")
    }

    static func spotifyTracksSummary(_ playable: Int, _ ambiguous: Int, _ unavailable: Int) -> String {
        String(
            format: tr(
                "spotify_tracks_summary",
                fallback: "%1$lld playable · %2$lld choose match · %3$lld unavailable"),
            locale: LanguageBundle.locale, playable, ambiguous, unavailable)
    }

    static var spotifyPlayMatched: String {
        tr("spotify_play_matched", fallback: "Play matched")
    }

    static var onboardingWelcomeTitle: String {
        tr("onboarding_welcome_title", fallback: "Welcome to BitChord")
    }

    static var onboardingWelcomeSubtitle: String {
        tr("onboarding_welcome_subtitle", fallback: "Stream music your way, with or without an account.")
    }

    static var onboardingNameLabel: String {
        tr("onboarding_name_label", fallback: "Your name (optional)")
    }

    static var onboardingNamePlaceholder: String {
        tr("onboarding_name_placeholder", fallback: "Display name")
    }

    static var onboardingSignInHint: String {
        tr(
            "onboarding_sign_in_hint",
            fallback: "Sync your library, liked songs, and playlists, or skip and start listening right away.")
    }

    static var onboardingContinue: String {
        tr("onboarding_continue", fallback: "Continue to music")
    }

    static var onboardingSkip: String {
        tr("onboarding_skip", fallback: "Skip")
    }

    static var mixes: String {
        tr("mixes", fallback: "Mixes")
    }

    static var mixesNamed: String {
        tr("mixes_named", fallback: "Named mixes")
    }

    static var mixesPersonal: String {
        tr("mixes_personal", fallback: "Personal mixes")
    }

    static var mixesMood: String {
        tr("mixes_mood", fallback: "Mood mixes")
    }

    static var mixesEmpty: String {
        tr("mixes_empty", fallback: "No mixes available right now")
    }

    static var homeControls: String {
        tr("home_controls", fallback: "Customize Home")
    }

    static var homeControlsTitle: String {
        tr("home_controls_title", fallback: "Home visibility")
    }

    static var homeShowRecents: String {
        tr("home_show_recents", fallback: "Show Recents")
    }

    static var homeShowRecentsSubtitle: String {
        tr("home_show_recents_subtitle", fallback: "Display recently played tracks at the top of Home")
    }

    static var homeShowTopPicks: String {
        tr("home_show_top_picks", fallback: "Show Top Picks")
    }

    static var homeShowTopPicksSubtitle: String {
        tr("home_show_top_picks_subtitle", fallback: "Display Quick picks and Top picks shelves on Home")
    }

    static var homeShowMoods: String {
        tr("home_show_moods", fallback: "Show Moods")
    }

    static var homeShowMoodsSubtitle: String {
        tr("home_show_moods_subtitle", fallback: "Display mood and vibe shelves on Home")
    }

    static var homeHideVideos: String {
        tr("home_hide_videos", fallback: "Hide videos on Home")
    }

    static var homeHideVideosSubtitle: String {
        tr(
            "home_hide_videos_subtitle",
            fallback: "Hide music videos and video shelves on Home without affecting Search")
    }

    static var homeNothingVisible: String {
        tr("home_nothing_visible", fallback: "All Home shelves are hidden by your visibility settings.")
    }

    static var songInfo: String {
        tr("song_info", fallback: "Song info")
    }

    static var songInfoAlbum: String {
        tr("song_info_album", fallback: "Album")
    }

    static var songInfoReleaseDate: String {
        tr("song_info_release_date", fallback: "Release date")
    }

    static var songInfoViews: String {
        tr("song_info_views", fallback: "Views")
    }

    static var songInfoLikes: String {
        tr("song_info_likes", fallback: "Likes")
    }

    static var songInfoComments: String {
        tr("song_info_comments", fallback: "Comments")
    }

    static var songInfoCredits: String {
        tr("song_info_credits", fallback: "Credits")
    }

    static var songInfoUnavailable: String {
        tr("song_info_unavailable", fallback: "—")
    }

    static var songInfoNoCredits: String {
        tr("song_info_no_credits", fallback: "No credits available")
    }

    static var songInfoLoadFailed: String {
        tr("song_info_load_failed", fallback: "Couldn’t load song info")
    }

    static var songInfoLoading: String {
        tr("song_info_loading", fallback: "Loading song info…")
    }

    static var artistSignature: String {
        tr("artist_signature", fallback: "Artist signatures")
    }

    static var artistSignatureSubtitle: String {
        tr(
            "artist_signature_subtitle",
            fallback: "Fetch artist signature artwork from a custom HTTPS service when no title logo is available"
        )
    }

    static var artistSignatureEnable: String {
        tr("artist_signature_enable", fallback: "Enable signature artwork")
    }

    static var artistSignatureEnableSubtitle: String {
        tr(
            "artist_signature_enable_subtitle",
            fallback: "Ask your configured endpoint only when an artist has no catalogue logo"
        )
    }

    static var artistSignatureApiUrl: String {
        tr("artist_signature_api_url", fallback: "Signature API URL")
    }

    static var artistSignatureApiPlaceholder: String {
        tr("artist_signature_api_placeholder", fallback: "https://signatures.example.com/artist")
    }

    static var artistSignatureApiFooter: String {
        tr(
            "artist_signature_api_footer",
            fallback: "Requests are only sent over HTTPS when you opt in and no catalogue logo is found."
        )
    }

    static var artistSignatureInvalidUrl: String {
        tr("artist_signature_invalid_url", fallback: "Enter a valid https:// URL with a host name.")
    }

    static var artistSignatureClear: String {
        tr("artist_signature_clear", fallback: "Clear configuration")
    }

    static var showTotalTime: String {
        tr("show_total_time", fallback: "Show total duration")
    }

    static var showTotalTimeSubtitle: String {
        tr("show_total_time_subtitle", fallback: "Show total track length instead of remaining time on the player")
    }

    static var showLyricsPreview: String {
        tr("show_lyrics_preview", fallback: "Show lyrics preview")
    }

    static var showLyricsPreviewSubtitle: String {
        tr("show_lyrics_preview_subtitle", fallback: "Display the current lyric line above the progress bar")
    }

    static var hidePlayerStatusBar: String {
        tr("hide_player_status_bar", fallback: "Hide player status bar")
    }

    static var hidePlayerStatusBarSubtitle: String {
        tr("hide_player_status_bar_subtitle", fallback: "Hide the status bar while the full-screen player is open")
    }

    static var showPartyShortcut: String {
        tr("show_party_shortcut", fallback: "Show Listen Together shortcut")
    }

    static var showPartyShortcutSubtitle: String {
        tr("show_party_shortcut_subtitle", fallback: "Keep the party shortcut beside the audio output button")
    }

    static var simplePlayerLayout: String {
        tr("simple_player_layout", fallback: "Simple player layout")
    }

    static var simplePlayerLayoutSubtitle: String {
        tr("simple_player_layout_subtitle", fallback: "Use a streamlined player with essential playback controls")
    }

    static var squareVideoThumbnails: String {
        tr("square_video_thumbnails", fallback: "Square video thumbnails")
    }

    static var squareVideoThumbnailsSubtitle: String {
        tr("square_video_thumbnails_subtitle", fallback: "Crop widescreen video thumbnails to square frames")
    }

    static var showDetailArtwork: String {
        tr("show_detail_artwork", fallback: "Show header artwork")
    }

    static var showDetailArtworkSubtitle: String {
        tr(
            "show_detail_artwork_subtitle",
            fallback: "Display hero artwork banners on album, playlist, and artist pages"
        )
    }

    static var appFont: String {
        tr("app_font", fallback: "App font")
    }

    static var appFontSubtitle: String {
        tr("app_font_subtitle", fallback: "Choose the typeface used across the app")
    }

    static var appFontSystem: String {
        tr("app_font_system", fallback: "System")
    }

    static var appFontSystemDetail: String {
        tr("app_font_system_detail", fallback: "Standard iOS sans-serif typeface")
    }

    static var appFontRounded: String {
        tr("app_font_rounded", fallback: "Rounded")
    }

    static var appFontRoundedDetail: String {
        tr("app_font_rounded_detail", fallback: "Soft, rounded letterforms")
    }

    static var appFontSerif: String {
        tr("app_font_serif", fallback: "Serif")
    }

    static var appFontSerifDetail: String {
        tr("app_font_serif_detail", fallback: "Classic editorial serif typeface")
    }

    static var appFontMonospaced: String {
        tr("app_font_monospaced", fallback: "Monospaced")
    }

    static var appFontMonospacedDetail: String {
        tr("app_font_monospaced_detail", fallback: "Fixed-width technical typeface")
    }
}
