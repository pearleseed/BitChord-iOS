import BitChordCore
import Lyrics
import SwiftUI

// MARK: - The list

private struct LyricsAttributionFooter: View {
    let attribution: LyricsAttribution

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(attribution.provider ?? tr(.lyricsAttributionUnknown))
                .fontWeight(.semibold)
            if let uploader = attribution.uploader {
                Link(tr(.lyricsAttributionUploader(uploader.name)), destination: uploader.url)
            }
            if let maker = attribution.maker {
                Link(tr(.lyricsAttributionMaker(maker.name)), destination: maker.url)
            }
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, LyricsPanelMetrics.glowRoom)
        .padding(.vertical, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.attribution")
    }
}

/// The scrolling stack of lines, its auto-follow, and the hand-scroll hand-over.
struct LyricsList: View {
    let model: LyricsPanelModel
    let subLines: [LyricLine]?
    let trackKey: String
    let clock: LyricFrameClock
    let playing: Bool
    let blurEnabled: Bool
    let glowing: Bool
    let rises: Bool
    let letterByLetter: Bool
    let reduceMotion: Bool
    let systemReduceMotion: Bool
    let particleTrigger: Int
    /// A pick is open: the page holds still, the lower-half tap stands down, and the rows light up
    /// rather than seek.
    let picking: Bool
    /// Which lines are chosen, as indices into the list.
    let picks: Set<Int>
    /// Whether this panel can turn picked lines into a card at all.
    let canPick: Bool
    let onPick: (Int) -> Void
    let onToggle: (Int) -> Void
    let onSeek: (Int) -> Void
    let attribution: LyricsAttribution?

    @Environment(\.lyricsPanelChrome) var chrome
    @State private var hasViewport = false
    /// Keyed to the track, not the lines: toggling a translation replaces every line while the
    /// reader's place in the song is unchanged, and must not snap the page back to the top.
    @State private var placedTrack: String?
    @State private var visibleRows: Set<Int> = []
    /// The page's journey to the playing line, for the rows that fan out behind it.
    @State private var fan = LyricFan()
    /// Where each row on screen sits in the list's frame. Plain storage, not state: it changes
    /// every scrolled frame and nothing is drawn from it.
    @State private var positions = LyricListPositions()
    /// When the page's last move ends. Plain storage.
    @State private var followScroll = FollowScroll()
    /// When a line that landed mid-move gets its follow, once that move is over. A `.task(id:)`
    /// waits on it, so the wait dies with the panel and a cancelled wait skips the follow.
    @State private var catchUpAt: Date?
    /// The instrumental row standing open: the one the page is on. It opens and closes inside the
    /// page's own move, so the rows around it travel with the page.
    @State var openGap: Int?
    @State private var scrollTravel: CGFloat = 0
    @State private var lastDragY: CGFloat?
    /// A lower-half tap that brought the controls back rather than seeking.
    @State var tapRevealedAt: Date?

    nonisolated private static let space = "lyrics.list"

}

extension LyricsList {

    @ViewBuilder
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
                        row(index: index, line: line)
                            .modifier(
                                LyricFanOut(
                                    elapsedMs: fan.elapsedMs,
                                    delta: fan.delta,
                                    durationMs: fan.durationMs,
                                    delayMs: LyricHandover.delayMs(
                                        behind: LyricHandover.behind(
                                            index: index, focus: model.focusLine, delta: fan.delta),
                                        durationMs: fan.durationMs
                                    )
                                )
                            )
                            .id(index)
                            .onGeometryChange(
                                for: CGFloat.self,
                                of: { $0.frame(in: .named(Self.space)).minY },
                                action: { positions.rowTops[index] = $0 }
                            )
                            .onAppear { visibleRows.insert(index) }
                            .onDisappear {
                                visibleRows.remove(index)
                                positions.rowTops[index] = nil
                            }
                    }
                    if let attribution {
                        LyricsAttributionFooter(attribution: attribution)
                    }
                    // Keep the last line reachable without publishing the deck's animated height.
                    Color.clear
                        .containerRelativeFrame(.vertical) { height, _ in height * 0.8 }
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, max(chrome.bleed - LyricsPanelMetrics.glowRoom, 0))
                .animation(reduceMotion ? nil : LyricMotion.easing(milliseconds: 460), value: subLines == nil)
            }
            .scrollBounceBehavior(.basedOnSize)
            .textSelection(.disabled)
            // The followed line rests at this margin, whatever its height: see followAnchor.
            .contentMargins(.top, LyricsPanelMetrics.followTop, for: .scrollContent)
            .coordinateSpace(name: Self.space)
            // Masked before bleeding out: a mask applied after the negative padding is sized to the
            // panel's own column, which shaved the bloom and every start-aligned line's first
            // letters, and knocked the platform-drawn lines off their frames.
            .mask(fadingEdges)
            .padding(.horizontal, -chrome.bleed)
            .onGeometryChange(
                for: CGFloat.self, of: { $0.size.height },
                action: { height in
                    positions.height = height
                    let ready = height > 0
                    if ready != hasViewport { hasViewport = ready }
                }
            )
            .modifier(ScrollInteractionTracking(model: model, onTravel: travel))
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                    // With the controls away, the lower half of the page is the way to bring them back;
                    // a tap there reveals instead of seeking (LyricsControlsGesture.kt). A pick has the
                    // whole panel to itself: the transport must not surface under somebody choosing
                    // lines.
                    guard !chrome.controlsOpen, !picking, !model.isScrolling, hasViewport,
                        value.location.y >= positions.height / 2
                    else { return }
                    tapRevealedAt = Date()
                    chrome.onRevealControls()
                }
            )
            .onChange(of: followKey, initial: true) { follow(proxy) }
            .onChange(of: model.isScrolling) { _, scrolling in chrome.onScrollingChange(scrolling) }
            .task(id: catchUpAt) {
                guard let wake = catchUpAt else { return }
                do { try await Task.sleep(for: .seconds(max(wake.timeIntervalSinceNow, 0))) } catch { return }
                catchUpAt = nil
                follow(proxy, catchingUp: true)
            }
            .task(
                id: BrowseTimer(
                    browsing: model.browsing, activeOnScreen: activeOnScreen, scrolling: model.isScrolling,
                    playing: playing)
            ) {
                // Paused, there's no song to follow back to: a hand scroll stays where it was left.
                guard playing, model.browsing, activeOnScreen, !model.isScrolling else { return }
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { model.browsing = false }
            }
            .task(
                id: BrowseTimer(
                    browsing: model.browsing, activeOnScreen: false, scrolling: model.isScrolling, playing: playing)
            ) {
                guard playing, model.browsing, !model.isScrolling else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { model.browsing = false }
            }
        }
    }

    private struct BrowseTimer: Hashable {
        var browsing: Bool
        var activeOnScreen: Bool
        var scrolling: Bool
        var playing: Bool
    }

    private struct FollowKey: Equatable {
        var focus: Int
        var browsing: Bool
        var picking: Bool
        var controlsOpen: Bool
        var active: Bool
        var track: String
        var hasViewport: Bool
    }

    private var followKey: FollowKey {
        FollowKey(
            focus: model.focusLine, browsing: model.browsing, picking: picking, controlsOpen: chrome.controlsOpen,
            active: chrome.active, track: trackKey, hasViewport: hasViewport)
    }

    private var activeOnScreen: Bool { visibleRows.contains(model.focusLine) }

    /// Keeps the line being sung at the top of the page, arriving on the run-up's own duration
    /// and curve so the move ends as the words start.
    func follow(_ proxy: ScrollViewProxy, catchingUp: Bool = false) {
        let focus = model.focusLine
        let gap = model.lines.indices.contains(focus) && model.lines[focus].isGap ? focus : nil
        guard chrome.active, model.isSynced, !model.browsing, !picking, model.lines.indices.contains(focus), hasViewport
        else {
            // No move to ride on: the break still opens and closes, on its own.
            if gap != openGap { withAnimation(LyricMotion.settle) { openGap = gap } }
            return
        }
        // An animated scrollTo issued while the last one is still running is lost: the page
        // finishes the old move and the sung line rests a row low. Android retargets
        // the running scroll; here a line that lands mid-move follows once that move is over. Only
        // a move on this track counts: a new track's first placement has no running move to wait for.
        let now = Date()
        if let left = followScroll.remaining(track: trackKey, now: now) {
            // A frame past the move's end.
            if catchUpAt == nil { catchUpAt = now.addingTimeInterval(left + 0.02) }
            return
        }
        // Moving now: a wait still under way is for a line this move already covers.
        if catchUpAt != nil { catchUpAt = nil }
        let runUp = LyricFocus.scrollLeadMs(model.lines, positionMs: clock.positionMs)
        let motion = LyricMotion.follow(
            placed: placedTrack == trackKey,
            systemReduceMotion: systemReduceMotion,
            rowOnScreen: visibleRows.contains(focus),
            leadMs: catchingUp
                ? LyricMotion.catchUpMs(
                    lineStartMs: model.lines[focus].timeMs, positionMs: clock.positionMs, runUpMs: runUp)
                : runUp
        )
        placedTrack = trackKey
        followScroll.began(track: trackKey, now: now, duration: Double(motion.durationMs) / 1_000)
        // Only a glide fans the rows. Any other move (a new track's first placement, a seek, a
        // staged or short-eased move) drops a fan still running, or its rows keep the old offsets
        // through the new move.
        if case .glide = motion {} else if fan.elapsedMs != 0 { endFan(run: fan.run) }
        guard let animation = motion.animation else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openGap = gap
                proxy.scrollTo(focus, anchor: LyricsPanelMetrics.followAnchor)
            }
            return
        }
        // Started in the same turn as the scroll, so the rows and the page they trail share a clock.
        if case .glide(let milliseconds) = motion { startFan(to: focus, durationMs: milliseconds) }
        // The break's row opens or closes in the same transaction as the scroll. Changed
        // on its own clock, the rows around it jumped as it did, a move still running was cut short,
        // and the line after it, already at the top, was pulled up past it: a ScrollView keeps its
        // offset when a row above shrinks, where Android's list keeps the top line in place.
        withAnimation(animation) {
            openGap = gap
            proxy.scrollTo(focus, anchor: LyricsPanelMetrics.followAnchor)
        }
    }

    /// Sets the rows after `focus` off behind the page. Android restarts the run when a newer line
    /// lands mid-move; here a move still under way just drops its offsets and the new one goes
    /// without them, which only a line shorter than the run-up reaches.
    private func startFan(to focus: Int, durationMs: Int) {
        let idle = fan.elapsedMs == 0
        // Onto a break, the row opening under the page pushes the rows behind it back down: they
        // barely move, and there is nothing to trail.
        guard idle, !model.lines[focus].isGap, let top = positions.rowTops[focus],
            abs(top - LyricsPanelMetrics.followTop) > 1
        else {
            if !idle { endFan(run: fan.run) }
            return
        }
        let run = fan.run + 1
        let span = LyricHandover.spanMs(durationMs: durationMs)
        fan = LyricFan(run: run, delta: top - LyricsPanelMetrics.followTop, durationMs: durationMs, elapsedMs: 0)
        withAnimation(.linear(duration: span / 1_000), completionCriteria: .logicallyComplete) {
            fan.elapsedMs = span
        } completion: {
            endFan(run: run)
        }
    }

    /// Every row is back in its place by now, so dropping the offsets moves nothing.
    private func endFan(run: Int) {
        guard fan.run == run else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { fan = LyricFan(run: run) }
    }

    /// Reading on hides the player; coming back up brings it out again. Direction comes from the
    /// finger's own travel, and a change of mind starts the count over.
    func travel(_ delta: CGFloat) {
        guard delta != 0 else { return }
        if scrollTravel != 0, (scrollTravel > 0) != (delta > 0) { scrollTravel = 0 }
        scrollTravel += delta
        if scrollTravel >= LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            chrome.onHideControls()
        } else if scrollTravel <= -LyricsPanelMetrics.controlsScrollSlop {
            scrollTravel = 0
            // A pick owns the panel: the transport must not surface under somebody choosing lines
            // (Android's `onReveal = { if (!picking) onRevealControls() }`).
            if !picking { chrome.onRevealControls() }
        }
    }

    private var fadingEdges: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: LyricsPanelMetrics.edgeFade)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: LyricsPanelMetrics.edgeFade)
        }
    }
}
