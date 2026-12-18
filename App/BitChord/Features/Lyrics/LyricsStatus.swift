import Lyrics

/// The words the player shows about the lyrics (ports the `status` line and the toasts of
/// `rememberLyricsTranslation` in ui/player/PlayerLyrics.kt).
enum LyricsStatus {
    /// The line over the scrubber while the lyrics are open: what the translation is doing, else
    /// where the lyrics came from. Worked out in one place so the portrait and landscape players
    /// can't disagree about it.
    ///
    /// - Parameters:
    ///   - source: where the lines came from; nil for lyrics read out of a downloaded file.
    ///   - unavailable: the lookup came back empty.
    ///   - hasLyrics: there are lines to show.
    ///   - loadingText: what to say while the lookup is still out.
    @MainActor
    static func text(
        translation: LyricsTranslationController,
        source: LyricsSource?,
        unavailable: Bool,
        hasLyrics: Bool,
        loadingText: String
    ) -> String {
        let language = translation.targetLanguageName
        if translation.translationState == .loading { return tr(.translatingLyricsTo(language)) }
        if translation.romanizationState == .loading { return tr(.romanizingLyrics) }
        if translation.showingTranslation { return tr(.lyricsTranslatedTo(language)) }
        if translation.showingRomanization { return tr(.lyricsRomanized) }
        if translation.translationState == .sameLanguage { return tr(.lyricsAlreadyInLanguage(language)) }
        if translation.romanizationState == .sameLanguage { return tr(.lyricsAlreadyRomanized) }
        if let source { return tr(.lyricsBy(source.label)) }
        if unavailable { return tr(.noLyricsFound) }
        if !hasLyrics { return loadingText }
        return tr(.lyricsSavedWithDownload)
    }

    /// What a translation notice says (Android showed these as toasts; here they go through the
    /// player's notice).
    static func message(for kind: LyricsTranslationController.Notice.Kind) -> String {
        switch kind {
        case .alreadyInLanguage(let name): return tr(.lyricsAlreadyInLanguage(name))
        case .translationUnavailable: return tr(.lyricsTranslationUnavailable)
        case .alreadyRomanized: return tr(.lyricsAlreadyRomanized)
        case .romanizationUnavailable: return tr(.lyricsRomanizationUnavailable)
        }
    }
}
