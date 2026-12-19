import BitChordCore
import Lyrics
import SwiftUI

// MARK: - Rows

/// Dips under a finger the way a button does, and scales about the edge the line is written from.
private struct LyricRowButtonStyle: ButtonStyle {
    let active: Bool
    let alignEnd: Bool
    let systemReduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                LyricRowStyle.scale(pressed: configuration.isPressed, active: active),
                anchor: alignEnd ? .trailing : .leading
            )
            .animation(
                LyricMotion.easing(milliseconds: configuration.isPressed ? 120 : 400, reduceMotion: systemReduceMotion),
                value: configuration.isPressed
            )
            .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: active)
    }
}

/// The long press that starts a pick, or folds the line under the finger into one. Off where the
/// platform has no card to put the lines on, so a press that did nothing is never the only sign.
private struct LyricPickGesture: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .highPriorityGesture(
                LongPressGesture(minimumDuration: 0.5).onEnded { _ in action() },
                including: enabled ? .all : .none
            )
            .accessibilityAction(named: Text(tr(.share))) {
                if enabled { action() }
            }
    }
}

/// One line of the song: the lead, its translation or romanization, and the answering vocal
/// under it. They are one row — they scale and dim together, and tapping any of them seeks.
struct LyricRow: View {
    let line: LyricLine
    let sub: LyricLine?
    let active: Bool
    let sung: Bool
    let synced: Bool
    let alignEnd: Bool
    let duet: Bool
    let browsing: Bool
    let alpha: Double
    let blur: CGFloat
    let glowing: Bool
    let rises: Bool
    let letterByLetter: Bool
    /// Either Reduce setting: the sub-lyric reveal is switched off.
    let reduceMotion: Bool
    /// iOS's own: movement gives way to a short ease.
    let systemReduceMotion: Bool
    let clock: LyricFrameClock
    let particleTrigger: Int
    /// A pick is open: a tap chooses the line rather than seeking to it.
    let picking: Bool
    /// This line is one of the chosen ones, and says so on its own row.
    let picked: Bool
    /// Whether a long press can start a pick here at all.
    let canPick: Bool
    let onTap: () -> Void
    let onPick: () -> Void
    let onToggle: () -> Void

    var body: some View {
        let room = LyricsPanelMetrics.glowRoom
        let lead = synced ? LyricTypeface.synced : LyricTypeface.plain
        Button {
            if picking { onToggle() } else { onTap() }
        } label: {
            VStack(alignment: alignEnd ? .trailing : .leading, spacing: 0) {
                voice(line, typeface: lead, room: room, glow: glowing && !browsing ? LyricRowStyle.glowAlpha : 0)
                if let sub, sub.text.lyricDiffers(from: line.text) {
                    voice(sub, typeface: .sub, room: 0, glow: 0, particles: particleTrigger)
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .offset(y: -LyricsPanelMetrics.subTuck)
                        .opacity(LyricRowStyle.subAlpha)
                        .transition(subTransition)
                }
                if let backing = line.background {
                    voice(backing.withoutBracketPunctuation(), typeface: .backing, room: 0, glow: 0, backing: true)
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .opacity(LyricRowStyle.backingAlpha)
                    if let subBacking = sub?.background, subBacking.text.lyricDiffers(from: backing.text) {
                        voice(
                            subBacking.withoutBracketPunctuation(), typeface: .subBacking, room: 0, glow: 0,
                            backing: true
                        )
                        .padding(.horizontal, room)
                        .padding(.bottom, room)
                        .offset(y: -LyricsPanelMetrics.subTuck)
                        .opacity(LyricRowStyle.backingAlpha * LyricRowStyle.subAlpha)
                        .transition(subTransition)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: alignEnd ? .trailing : .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(LyricRowButtonStyle(active: active, alignEnd: alignEnd, systemReduceMotion: systemReduceMotion))
        // The chosen lines are marked on the row itself rather than with a mark beside it: a lane
        // down the side would have to be reserved for every line whether or not anybody was picking,
        // and this panel is words from edge to edge. Everything else dims a little instead, so what
        // is picked is read against what isn't.
        .background(rowFill, in: RoundedRectangle(cornerRadius: 10))
        // Long-press is the way in: a list of words gives no sign that pressing one does anything
        // beyond seeking. Where a card cannot be made there is nothing to pick, and a long press that
        // did nothing would be the only sign of it — so the gesture is off there.
        .disabled(!synced && !picking)
        // Outside `.disabled`: plain (untimed) lyrics have no seek, but their lines are still picked.
        .modifier(LyricPickGesture(enabled: canPick, action: onPick))
        // The lane the other voice sings in, kept clear.
        .padding(.leading, duet && alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .padding(.trailing, duet && !alignEnd ? LyricsPanelMetrics.duetLane : 0)
        .opacity(alpha)
        .blur(radius: blur)
        .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: alpha)
        .animation(LyricMotion.easing(milliseconds: 400, reduceMotion: systemReduceMotion), value: blur)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("lyrics.line")
        .accessibilityAddTraits(synced ? .isButton : .isStaticText)
        .accessibilityAddTraits(active ? .isSelected : [])
        // A chosen line is announced as chosen. The trait is taken by the line being sung, so the
        // pick says it in the value instead of sharing a word with playback.
        .accessibilityValue(picked ? tr(.selected) : "")
    }

    private var rowFill: Color {
        if picked { return .white.opacity(0.16) }
        if picking { return .white.opacity(0.05) }
        return .clear
    }

    private var subTransition: AnyTransition {
        reduceMotion
            ? .identity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: -12)),
                removal: .opacity.animation(.easeOut(duration: 0.26))
            )
    }

    private var accessibilityText: String {
        [line.text, sub.map(\.text), line.background?.withoutBracketPunctuation().text]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Word-synced voices sweep; the rest light whole the moment they start, and hold back until
    /// then so a line-synced source agrees with a word-synced one about what "not yet" looks like.
    private func voice(
        _ voice: LyricLine, typeface: LyricTypeface, room: CGFloat, glow: CGFloat, particles: Int = 0,
        backing: Bool = false
    ) -> some View {
        let sweeps = voice.isWordSynced
        let dim =
            sweeps
            ? LyricRowStyle.tailAlpha(sung: sung)
            : LyricRowStyle.litAlpha(synced: synced, sung: sung, active: active)
        return ScaledLyricVoice(
            line: voice,
            style: LyricVoiceStyle(
                typeface: typeface, alignEnd: alignEnd, room: room, sweeps: sweeps, letterByLetter: letterByLetter,
                rises: rises, feather: active, fadesBacking: backing && synced && !reduceMotion),
            dimAlpha: dim,
            glowAlpha: glow,
            clock: clock,
            particleTrigger: particles,
            reduceMotion: reduceMotion
        )
    }
}

/// ``LyricVoice`` at the reader's Dynamic Type size.
private struct ScaledLyricVoice: View {
    let line: LyricLine
    let style: LyricVoiceStyle
    let dimAlpha: Double
    let glowAlpha: CGFloat
    let clock: LyricFrameClock
    let particleTrigger: Int
    let reduceMotion: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        var scaled = style
        scaled.typeface = style.typeface.scaled(for: UIContentSizeCategory(dynamicTypeSize))
        return LyricVoice(
            line: line, style: scaled, dimAlpha: dimAlpha, glowAlpha: glowAlpha, clock: clock,
            particleTrigger: particleTrigger, reduceMotion: reduceMotion)
    }
}

/// A break between verses, counted out rather than marked: three dots lighting in turn across the
/// interlude. The row opens as the page moves onto it and closes as the page moves off it, so the
/// list carries no hole through the verses either side.
///
/// Android opens it on its own stamp and closes it on the next line's, each after the page has
/// moved. Here it rides the page's move instead, a run-up earlier (see `LyricsList.follow`).
struct LyricGapRow: View {
    @Environment(\.scenePhase) private var scenePhase
    let line: LyricLine
    let until: Int
    /// Whether the row stands open; animated by the transaction that changes it.
    let open: Bool
    let playing: Bool
    let active: Bool
    let alpha: Double
    let blur: CGFloat
    let clock: LyricFrameClock
    let systemReduceMotion: Bool
    /// A pick is open: a stray tap in the silence must not jump the song.
    let picking: Bool
    /// Whether the source stamps its lines at all. A gap is nothing to pick, so it only ever seeks.
    let canSeek: Bool
    let onTap: () -> Void

    var body: some View {
        let swell: CGFloat = open ? 1 : 0
        let metrics = LyricsPanelMetrics.self
        Button(action: onTap) {
            TimelineView(.animation(paused: !active || !playing || systemReduceMotion || scenePhase != .active)) { _ in
                let span = max(until - line.timeMs, 1)
                let through = min(max(Double(clock.positionMs - line.timeMs) / Double(span), 0), 1)
                HStack(spacing: metrics.gapDotGap) {
                    ForEach(0..<3, id: \.self) { dot in
                        let lit = min(max(through * 3 - Double(dot), 0), 1)
                        Circle()
                            .fill(.white.opacity(metrics.gapDotRest + (1 - metrics.gapDotRest) * lit))
                            .frame(width: metrics.gapDotSize, height: metrics.gapDotSize)
                    }
                }
            }
            .padding(metrics.glowRoom)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(!canSeek || picking)
        // Only the brightness rides the row's own clock. The size and fade of opening are
        // `openGap`'s transaction's: a second curve on them fought it when `open` and `active`
        // flipped together (first placement, a seek).
        .animation(LyricMotion.easing(milliseconds: active ? 400 : 350, reduceMotion: systemReduceMotion)) { row in
            row.opacity(alpha).blur(radius: blur)
        }
        .scaleEffect(metrics.gapRestScale + (1 - metrics.gapRestScale) * swell, anchor: .leading)
        .opacity(swell)
        .frame(height: (metrics.gapRowHeight + metrics.gapRowSpacing) * swell, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityLabel(tr(.instrumental))
        // Open, not active: the row is laid out a run-up before the break starts.
        .accessibilityHidden(!open)
    }
}

/// A "[Chorus]"-style heading in plain (Genius) lyrics, drawn as a small chip.
struct LyricSectionHeader: View {
    let text: String
    let first: Bool

    var body: some View {
        let title = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).trimmingCharacters(in: .whitespaces)
        Text(title.uppercased())
            .font(.caption2.weight(.bold))
            .tracking(1.3)
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, LyricsPanelMetrics.glowRoom)
            .padding(.top, first ? 6 : 24)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Stands in for the lyrics while the lookup is out: the shape of the page they will fill, a
/// band of light crossing the whole column.
struct LyricsSkeleton: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.prefersReducedMotion) private var reduceMotion

    /// One entry per line of the song, one fraction per row it wraps to.
    private static let blocks: [[CGFloat]] = [
        [0.97, 0.54],
        [0.92, 0.99, 0.41],
        [0.68],
        [0.95, 0.73],
        [0.89, 0.96, 0.37]
    ]
    private static let period: TimeInterval = 1.4

    var body: some View {
        GeometryReader { geometry in
            let column = geometry.size.width
            if reduceMotion {
                skeletonStack(column: column, sweep: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: scenePhase != .active)) { timeline in
                    let sweep =
                        timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
                        / Self.period
                    skeletonStack(column: column, sweep: sweep)
                }
            }
        }
        .padding(.top, LyricsPanelMetrics.topPadding)
        // The page has more bars than a short panel has room for. They stay inside the panel,
        // fading out at its foot the way the lines do, rather than running on over the
        // scrubber, the transport and the volume row below it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: LyricsPanelMetrics.edgeFade)
            }
        }
    }

    private func skeletonStack(column: CGFloat, sweep: Double?) -> some View {
        VStack(alignment: .leading, spacing: 35) {
            ForEach(Self.blocks.indices, id: \.self) { block in
                VStack(alignment: .leading, spacing: 15) {
                    ForEach(Self.blocks[block].indices, id: \.self) { row in
                        bar(width: column * Self.blocks[block][row], column: column, sweep: sweep)
                    }
                }
            }
        }
    }

    /// Every bar sweeps against the column's width rather than its own, so one band crosses the page.
    func bar(width: CGFloat, column: CGFloat, sweep: Double?) -> some View {
        let band = column * 0.45
        return RoundedRectangle(cornerRadius: 4)
            .fill(.white.opacity(0.10))
            .overlay(alignment: .leading) {
                if let sweep {
                    let startX = -band + CGFloat(sweep) * (column + band * 2)
                    LinearGradient(
                        colors: [.white.opacity(0.10), .white.opacity(0.26), .white.opacity(0.10)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: band)
                    .offset(x: startX)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .frame(width: width, height: 26)
    }
}
