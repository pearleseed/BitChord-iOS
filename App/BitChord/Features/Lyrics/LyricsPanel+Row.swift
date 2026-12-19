import BitChordCore
import Lyrics
import SwiftUI

extension LyricsList {

    // MARK: Rows

    @ViewBuilder
    func row(index: Int, line: LyricLine) -> some View {
        let synced = model.isSynced
        if !synced && GeniusProvider.isSectionHeader(line.text) {
            LyricSectionHeader(text: line.text, first: index == 0)
        } else if !synced && line.isGap {
            Color.clear.frame(height: 14)
        } else {
            let offset = model.offset(of: index)
            let active = model.isActive(index)
            let alpha = LyricRowStyle.alpha(synced: synced, active: active, browsing: model.browsing, distance: offset)
            let blur = LyricRowStyle.blur(
                synced: synced, active: active, browsing: model.browsing, distance: offset, blurEnabled: blurEnabled)
            if line.isGap {
                gapRow(index: index, line: line, active: active, alpha: alpha, blur: blur)
            } else {
                let focus = model.focusLine
                LyricRow(
                    line: line,
                    sub: subLines.flatMap { $0.indices.contains(index) ? $0[index] : nil },
                    active: active,
                    sung: offset < 0,
                    synced: synced,
                    alignEnd: model.isDuet && line.alignment == .end,
                    duet: model.isDuet,
                    browsing: model.browsing,
                    alpha: alpha,
                    blur: blur,
                    glowing: glowing,
                    rises: rises,
                    letterByLetter: letterByLetter,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    clock: clock,
                    // Only the rows in front of the reader get the particle pass.
                    particleTrigger: (synced ? abs(index - focus) <= 1 : index < 4) ? particleTrigger : 0,
                    picking: picking,
                    picked: picks.contains(index),
                    canPick: canPick,
                    onTap: { seek(line) },
                    onPick: { onPick(index) },
                    onToggle: { onToggle(index) }
                )
            }
        }
    }

    private func gapRow(index: Int, line: LyricLine, active: Bool, alpha: Double, blur: CGFloat) -> some View {
        LyricGapRow(
            line: line,
            until: model.lines.indices.contains(index + 1) ? model.lines[index + 1].timeMs : line.endMs,
            open: openGap == index,
            playing: playing,
            active: active,
            alpha: alpha,
            blur: blur,
            clock: clock,
            systemReduceMotion: systemReduceMotion,
            picking: picking,
            canSeek: model.isSynced,
            onTap: { seek(line) }
        )
    }

    func seek(_ line: LyricLine) {
        guard model.isSynced else { return }
        // A lower-half tap that just brought the controls back isn't also a seek. The two
        // gestures end on the same touch, in either order, so the check waits a turn.
        DispatchQueue.main.async {
            if let revealed = tapRevealedAt, Date().timeIntervalSince(revealed) < 0.4 { return }
            onSeek(line.timeMs)
        }
    }
}

/// Follows the reader's own scrolling: a drag starts a browse, and the finger's travel decides
/// whether the player's controls go away or come back. Only direct input counts — the panel
/// scrolls itself every time a line lands, and that is not somebody reading on.
struct ScrollInteractionTracking: ViewModifier {
    let model: LyricsPanelModel
    let onTravel: (CGFloat) -> Void

    @State private var interacting = false
    @State private var lastOffset: CGFloat?
    @State private var lastDrag: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    interacting = phase == .interacting
                    if phase == .interacting, !model.browsing { model.browsing = true }
                    let scrolling = phase == .interacting || phase == .decelerating
                    if scrolling != model.isScrolling { model.isScrolling = scrolling }
                    if phase != .interacting { lastOffset = nil }
                }
                .onScrollGeometryChange(
                    for: CGFloat.self, of: { $0.contentOffset.y },
                    action: { _, offset in
                        guard interacting else { return }
                        if let lastOffset { onTravel(offset - lastOffset) }
                        lastOffset = offset
                    })
        } else {
            // iOS 17 has no scroll phases; a simultaneous drag sees the same finger.
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        if !model.browsing { model.browsing = true }
                        if !model.isScrolling { model.isScrolling = true }
                        if let lastDrag { onTravel(-(value.translation.height - lastDrag)) }
                        lastDrag = value.translation.height
                    }
                    .onEnded { _ in
                        lastDrag = nil
                        model.isScrolling = false
                    }
            )
        }
    }
}

// MARK: - Fan-out

/// One move of the page to a new line, as the rows behind it see it.
struct LyricFan: Equatable {
    var run = 0
    /// How far the page is going.
    var delta: CGFloat = 0
    var durationMs = 0
    /// Milliseconds into the move: set to the move's span inside a linear animation, so the rows
    /// read it frame by frame without the list being rebuilt each time.
    var elapsedMs: Double = 0
}

/// When the page's last move ends, and which track's lines it was moving over.
final class FollowScroll {
    private var busyUntil: Date?
    private var busyTrack: String?

    /// Seconds until the page's move is over, or nil when it is free to take another. A move over
    /// another track's lines says nothing about this one's.
    func remaining(track: String, now: Date) -> TimeInterval? {
        guard busyTrack == track, let busy = busyUntil, now < busy else { return nil }
        return busy.timeIntervalSince(now)
    }

    func began(track: String, now: Date, duration: TimeInterval) {
        busyTrack = track
        busyUntil = now.addingTimeInterval(duration)
    }
}

final class LyricListPositions {
    var height: CGFloat = 0
    var rowTops: [Int: CGFloat] = [:]
}

/// Holds a row back against the page's own scroll (Android: the row's `translationY`). The page has
/// already taken the row part of the way, so giving back what it has not earned yet leaves the row
/// trailing; a row with no delay reads nothing and sits exactly still against the list.
struct LyricFanOut: GeometryEffect {
    var elapsedMs: Double
    let delta: CGFloat
    let durationMs: Int
    let delayMs: Double

    var animatableData: Double {
        get { elapsedMs }
        set { elapsedMs = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: 0,
                y: LyricHandover.shift(delta: delta, elapsedMs: elapsedMs, durationMs: durationMs, delayMs: delayMs)
            ))
    }
}
