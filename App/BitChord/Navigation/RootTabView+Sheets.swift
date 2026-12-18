import SwiftUI

/// The view for a modal sheet presented from ``RootTabView``.
struct SheetDestination: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .historySongActions(let song, let id):
            SongActionsSheet(song: song, historyEntryID: id)
                .presentationDetents([.medium, .large])
        case .songActions(let song):
            SongActionsSheet(song: song)
                .presentationDetents([.medium, .large])
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .queuePlaylistPicker(let songs):
            PlaylistPickerSheet(songs: songs, showsLocalPlaylists: true)
                .presentationDetents([.medium, .large])
        case .spotifyImport:
            SpotifyImportSheet()
                .presentationDetents([.large])
        case .downloadManager:
            DownloadManagerSheet()
                .presentationDetents([.medium, .large])
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet()
                .presentationDetents([.medium, .large])
        case .translationLanguage:
            TranslationLanguageSheet()
        case .profileSwitcher:
            ProfileSwitcher()
                .presentationDetents([.medium, .large])
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .partyInvite:
            PartyInviteSheetHost()
        }
    }
}

private struct PartyInviteSheetHost: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ListenTogetherScreen()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if #available(iOS 26.0, *) {
                            Button(role: .close) { dismiss() }
                        } else {
                            Button {
                                dismiss()
                            } label: {
                                Image(systemName: AppSymbol.close)
                            }
                            .accessibilityLabel(tr(.close))
                        }
                    }
                }
        }
    }
}
