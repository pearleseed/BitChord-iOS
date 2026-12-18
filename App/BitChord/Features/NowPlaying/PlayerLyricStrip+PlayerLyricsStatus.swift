import BitChordCore
import Lyrics
import SwiftUI

/// While the lyrics are open, the strip's slot says where they came from, with the provider picker
/// inline (LyricsStatusWithChange): the status takes what it needs and gives way first, "Change"
/// always shows in full.
struct PlayerLyricsStatus: View {
    let session: LyricsSession
    var onChange: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            let status = Self.status(session)
            if !status.isEmpty {
                Text(status)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Button {
                Haptics.shared.play(.select)
                onChange()
            } label: {
                Text(tr(.changeLyricsProvider))
                    .underline()
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nowPlaying.changeLyricsProvider")
            Spacer(minLength: 0)
        }
        .font(.headline)
        .frame(height: 26)
        .offset(y: 6)
    }

    /// Android's status line without the translation states (the translation lives with the
    /// panel): who the lyrics are by, that there are none, or — still looking — nothing yet.
    static func status(_ session: LyricsSession) -> String {
        if let source = session.source { return tr(.lyricsBy(source.label)) }
        let hasLyrics = !(session.lines ?? []).isEmpty
        if session.isChecked, !hasLyrics { return tr(.noLyricsFound) }
        if !hasLyrics { return "" }
        return tr(.lyricsSavedWithDownload)
    }
}

/// "Lyrics not available", held for five seconds and then faded out, so a track without lyrics
/// doesn't carry the notice for its whole length (PlayerLyrics.kt's `LyricsUnavailableLine`).
struct LyricsUnavailableLine: View {
    let trackKey: String

    static let hold: TimeInterval = 5
    static let fade: TimeInterval = 0.9

    @State private var visible = true

    var body: some View {
        Text(tr(.lyricsNotAvailable))
            .foregroundStyle(.white.opacity(0.55))
            .opacity(visible ? 1 : 0)
            .task(id: trackKey) {
                visible = true
                try? await Task.sleep(for: .seconds(Self.hold))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: Self.fade)) { visible = false }
            }
    }
}

/// Which words the strip shows at a position.
enum PlayerLyricLine {
    /// Whether any line carries a time: plain lyrics have none to follow.
    static func isSynced(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.timeMs > 0 }
    }

    /// Whether the strip is between sung lines at `positionMs`: before the first, or in a gap.
    static func isInstrumental(_ lines: [LyricLine], positionMs: Int, offsetMs: Int) -> Bool {
        let adjusted = LyricsOffset.adjustedPosition(positionMs: positionMs, offsetMs: offsetMs)
        guard let index = lines.lastIndex(where: { $0.timeMs <= adjusted }) else { return true }
        return lines[index].isGap
    }

    /// The line at `positionMs` (less the listener's offset), or "Instrumental" in a gap or before
    /// the first sung line.
    static func text(_ lines: [LyricLine], positionMs: Int, offsetMs: Int) -> String {
        let adjusted = LyricsOffset.adjustedPosition(positionMs: positionMs, offsetMs: offsetMs)
        guard let index = lines.lastIndex(where: { $0.timeMs <= adjusted }) else { return tr(.instrumental) }
        let line = lines[index]
        return line.isGap ? tr(.instrumental) : line.text
    }
}
