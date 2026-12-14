import BitChordCore
import SwiftUI

extension AppFontChoice {
    var fontDesign: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

/// Pure presentation policies for the Now Playing and collection/browse preferences.
enum PlayerPreferences {
    /// Returns total duration seconds when `total` is true, or clamped remaining seconds otherwise.
    static func displaySeconds(duration: Int, position: Int, total: Bool) -> Int {
        let safeDuration = max(duration, 0)
        if total { return safeDuration }
        let safePosition = min(max(position, 0), safeDuration)
        return safeDuration - safePosition
    }

    /// Formats the trailing scrubber timestamp (`"m:ss"` when showing total, `"-m:ss"` when remaining).
    static func trailingLabel(duration: TimeInterval, fraction: Double, showTotal: Bool) -> String {
        guard duration.isFinite, duration > 0 else { return "--:--" }
        let clampedFraction = min(max(fraction, 0), 1)
        let elapsed = floor(duration * clampedFraction)
        let seconds = displaySeconds(duration: Int(duration), position: Int(elapsed), total: showTotal)
        let formatted = PlayerTime.format(TimeInterval(seconds))
        return showTotal ? formatted : "-" + formatted
    }

    /// Inline lyric preview is shown only when synced lyrics and preview are on, and simple layout is off.
    static func showsLyricPreview(syncedLyrics: Bool, showLyricsPreview: Bool, simpleLayout: Bool) -> Bool {
        syncedLyrics && showLyricsPreview && !simpleLayout
    }

    /// Party shortcut stays visible while in a party even when the shortcut preference is off.
    static func showsPartyShortcut(setting: Bool, inParty: Bool) -> Bool {
        setting || inParty
    }

    /// Widescreen 16:9 thumbnails apply only to video items when square video thumbnails are disabled.
    static func usesWidescreenThumbnail(isVideo: Bool, squareVideoThumbnails: Bool) -> Bool {
        isVideo && !squareVideoThumbnails
    }

    /// Aspect ratio (`width / height`) for thumbnails: 16:9 for widescreen video items, 1:1 otherwise.
    static func thumbnailAspectRatio(isVideo: Bool, squareVideoThumbnails: Bool) -> CGFloat {
        usesWidescreenThumbnail(isVideo: isVideo, squareVideoThumbnails: squareVideoThumbnails) ? (16.0 / 9.0) : 1.0
    }

    /// Portrait sleeve frame size: 16:9 widescreen for videos when `squareVideoThumbnails == false`, square otherwise.
    static func sleeveSize(
        availableWidth: CGFloat, availableHeight: CGFloat, isVideo: Bool, squareVideoThumbnails: Bool
    ) -> CGSize {
        if usesWidescreenThumbnail(isVideo: isVideo, squareVideoThumbnails: squareVideoThumbnails) {
            let maxArtHeight = max(
                availableHeight - NowPlayingLayout.artTitleGap - NowPlayingLayout.headerHeight,
                NowPlayingLayout.thumbSize
            )
            let width = max(min(availableWidth, maxArtHeight * (16.0 / 9.0)), NowPlayingLayout.thumbSize)
            let height = max((width * 9.0 / 16.0).rounded(), NowPlayingLayout.thumbSize)
            return CGSize(width: width, height: height)
        }
        let side = NowPlayingLayout.sleeveSide(width: availableWidth, height: availableHeight)
        return CGSize(width: side, height: side)
    }
}
