import BitChordCore
import Foundation

extension NowPlayingModel {
    /// Seeks to the verified highlight for `song`, clamped to `[0, duration]` when `duration > 0`.
    /// Returns the seek target when a seek was dispatched, or `nil` when refused.
    @discardableResult
    func jumpToHighlight(
        for song: Song?,
        duration: TimeInterval,
        showBestPart: Bool,
        seek: (TimeInterval) -> Void
    ) -> TimeInterval? {
        guard let ms = highlightStartMs(for: song?.videoId, showBestPart: showBestPart) else { return nil }
        let target = Self.clampedHighlightSeconds(ms: ms, duration: duration)
        seek(target)
        return target
    }

    /// Shared Best Part tap handler for the player's song actions menu.
    @discardableResult
    func jumpToHighlight(for song: Song, player: PlayerController, showBestPart: Bool) -> TimeInterval? {
        let effectiveDuration = player.duration > 0 ? player.duration : Double(song.durationMillis) / 1_000.0
        guard
            let target = jumpToHighlight(
                for: song, duration: effectiveDuration, showBestPart: showBestPart,
                seek: { player.seek(to: $0) })
        else { return nil }
        Haptics.shared.play(.select)
        return target
    }
}
