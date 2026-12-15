import BitChordCore
import Observation
import Replay
import SwiftUI
import UIKit

// Ports Android's ui/replay/year/ReplayYearStories.kt, ReplayYearHost.kt, and ReplayYearButton.kt:
// - 15 s annual Replay story cards with tap/swipe navigation, hold-to-pause, mute toggle, and haptics.
// - Resolves clip highlight start positions via ReplayHighlights (T33) with bounded concurrency.
// - Plays clips on an isolated YearClipPlayer so the main queue and stats are never mutated, and
//   restores main playback on exit only if no newer user playback command took over.

/// State & clock model for the annual Replay story, separated from SwiftUI for deterministic testing.
@MainActor
@Observable
final class ReplayYearStoryPlayer {
    static let muteDefaultsKey = "replay.year.muted"
    static let highlightConcurrency = 3
    static let backZone = 0.32
    static let maxTick: TimeInterval = 0.25

    let year: ReplayYear
    let pageDuration: TimeInterval
    @ObservationIgnored private let defaults: UserDefaults?

    private(set) var current: Int = 0
    private(set) var progress: Double = 0
    private(set) var building: Bool = false
    private(set) var highlights: [String: HighlightStart] = [:]
    private(set) var muted: Bool
    var held = false
    var paused = false
    var suspended = false

    @ObservationIgnored private var lastElapsedMs: Int64 = 0

    init(
        year: ReplayYear,
        pageDuration: TimeInterval = TimeInterval(YearHighlights.pageDurationMs) / 1_000,
        defaults: UserDefaults? = .standard
    ) {
        self.year = year
        self.pageDuration = pageDuration
        self.defaults = defaults
        self.muted = defaults?.bool(forKey: Self.muteDefaultsKey) ?? false
    }

    var slides: [YearSlide] { year.slides }
    var slide: YearSlide { slides.indices.contains(current) ? slides[current] : .summary }
    var isLast: Bool { current >= slides.count - 1 }
    var isRunning: Bool { !building && !held && !paused && !suspended }
    var currentSong: Song? { year.clips[slide] }

    var currentHighlightStartMs: Int64 {
        guard let song = currentSong else { return 0 }
        if let known = highlights[song.videoId] { return known.startMs }
        return HighlightLocator.fallbackMs(durationMs: Int64(song.durationMillis))
    }

    /// Resolves highlight start positions for all planned clips using T33's `ReplayHighlights`
    /// (up to 3 concurrent lookups, matching Android's semaphore).
    func loadHighlights(using locator: ReplayHighlights) async {
        let uniqueSongs = Array(
            Dictionary(grouping: year.clips.values, by: \.videoId).compactMap { $0.value.first })
        guard !uniqueSongs.isEmpty else {
            building = false
            return
        }
        building = true
        defer { building = false }

        var resolved: [String: HighlightStart] = [:]
        var index = 0
        await withTaskGroup(of: (String, HighlightStart).self) { group in
            while index < min(Self.highlightConcurrency, uniqueSongs.count) {
                let song = uniqueSongs[index]
                index += 1
                group.addTask {
                    let start = await locator.start(for: song)
                    return (song.videoId, start)
                }
            }
            while let (videoId, start) = await group.next() {
                resolved[videoId] = start
                if index < uniqueSongs.count, !Task.isCancelled {
                    let song = uniqueSongs[index]
                    index += 1
                    group.addTask {
                        let nextStart = await locator.start(for: song)
                        return (song.videoId, nextStart)
                    }
                }
            }
        }
        highlights = resolved
    }

    func toggleMuted() {
        muted.toggle()
        defaults?.set(muted, forKey: Self.muteDefaultsKey)
    }

    func tap(atX horizontal: CGFloat, width: CGFloat, layoutDirection: LayoutDirection = .leftToRight) {
        var fraction = width > 0 ? Double(horizontal / width) : 1
        if layoutDirection == .rightToLeft { fraction = 1 - fraction }
        step(forward: fraction >= Self.backZone)
    }

    func step(forward: Bool) {
        go(to: current + (forward ? 1 : -1))
    }

    func go(to index: Int) {
        guard !slides.isEmpty else { return }
        let clamped = min(max(index, 0), slides.count - 1)
        if clamped != current { current = clamped }
        progress = 0
        lastElapsedMs = 0
    }

    /// Advances the story clock by `seconds` and returns any haptic beats crossed during the tick.
    @discardableResult
    func tick(_ seconds: TimeInterval) -> [YearHaptic] {
        guard isRunning, pageDuration > 0, seconds > 0 else { return [] }
        let prevMs = lastElapsedMs
        progress = min(1, progress + seconds / pageDuration)
        let nowMs = Int64(progress * pageDuration * 1_000)
        lastElapsedMs = nowMs
        let crossed = YearHapticBeats.crossed(from: prevMs, to: nowMs, in: YearHapticBeats.beats(for: slide))
        if progress >= 1, !isLast {
            go(to: current + 1)
        }
        return crossed
    }

    static func isOnControl(
        _ point: CGPoint, in size: CGSize, layoutDirection: LayoutDirection = .leftToRight
    ) -> Bool {
        let fromTrailing = layoutDirection == .rightToLeft ? point.x : size.width - point.x
        // Close + mute sit in the top-trailing corner; share sits in the bottom-trailing corner.
        let onTopButtons = fromTrailing <= 120 && point.y <= 64
        let onShare = fromTrailing <= 76 && point.y >= size.height - 76
        return onTopButtons || onShare
    }
}

/// Full-screen 9:16 annual Replay story viewer with isolated clip playback and modal share sheet.
struct ReplayYearStories: View {
    let year: ReplayYear
    let highlights: ReplayHighlights?
    let mainPlayer: PlayerController?
    let photoSaver: ReplayPhotoSaver
    let onClose: () -> Void

    @State private var clipPlayer: YearClipPlayer
    @State private var story: ReplayYearStoryPlayer
    @State private var shareSlide: YearSlide?
    @State private var pressStarted: Date?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase

    init(
        year: ReplayYear,
        highlights: ReplayHighlights? = nil,
        mainPlayer: PlayerController? = nil,
        clipPlayer: YearClipPlayer,
        photoSaver: @escaping ReplayPhotoSaver = ReplayPhotos.live,
        onClose: @escaping () -> Void
    ) {
        self.year = year
        self.highlights = highlights
        self.mainPlayer = mainPlayer
        self.photoSaver = photoSaver
        self.onClose = onClose
        _clipPlayer = State(initialValue: clipPlayer)
        _story = State(initialValue: ReplayYearStoryPlayer(year: year))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { outer in
                let fitted = fittedNineSixteen(in: outer.size)
                ZStack {
                    ReplayYearSlideView(year: year, slide: story.slide)
                    if story.building {
                        buildingOverlay
                    }
                    chrome
                }
                .frame(width: fitted.width, height: fitted.height)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .contentShape(Rectangle())
                .gesture(storyGesture(in: fitted))
                .position(x: outer.size.width / 2, y: outer.size.height / 2)
            }
        }
        .statusBarHidden(true)
        .task {
            clipPlayer.setMuted(story.muted)
            clipPlayer.beginStory(with: mainPlayer)
            if let highlights {
                await story.loadHighlights(using: highlights)
            }
            playCurrentSlideClip()
            await runClock()
        }
        .onDisappear {
            clipPlayer.endStory(with: mainPlayer)
        }
        .onChange(of: story.current) { _, _ in
            playCurrentSlideClip()
        }
        .onChange(of: story.muted) { _, muted in
            clipPlayer.setMuted(muted)
        }
        .onChange(of: story.held) { _, held in
            clipPlayer.setHeld(held)
        }
        .onChange(of: shareSlide != nil) { _, presenting in
            story.paused = presenting
            clipPlayer.setHeld(presenting || story.held)
        }
        .onChange(of: scenePhase) { _, phase in
            story.suspended = voiceOver || phase != .active
            clipPlayer.setHeld(story.suspended || story.paused || story.held)
        }
        .onChange(of: voiceOver) { _, enabled in
            story.suspended = enabled || scenePhase != .active
        }
        .sheet(item: $shareSlide) { slide in
            ReplayYearShareSheet(year: year, slide: slide, saver: photoSaver)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("replayYear.stories")
    }

    private var buildingOverlay: some View {
        ZStack {
            Color.black.opacity(0.75)
            VStack(spacing: 14) {
                ProgressView()
                    .tint(.white)
                Text(L10n.replayYearBuilding)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .accessibilityIdentifier("replayYear.building")
    }

    private var chrome: some View {
        VStack {
            // Progress segments
            HStack(spacing: 4) {
                ForEach(Array(story.slides.enumerated()), id: \.offset) { idx, _ in
                    GeometryReader { bar in
                        let fill: Double =
                            idx < story.current ? 1 : (idx == story.current ? story.progress : 0)
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.28))
                            Capsule().fill(.white).frame(width: bar.size.width * fill)
                        }
                    }
                    .frame(height: 3)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            HStack {
                Spacer()
                Button {
                    story.toggleMuted()
                } label: {
                    Image(systemName: story.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel(story.muted ? L10n.replayYearUnmute : L10n.replayYearMute)
                .accessibilityIdentifier("replayYear.mute")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel(L10n.close)
                .accessibilityIdentifier("replayYear.close")
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            Spacer()

            HStack {
                Spacer()
                Button {
                    shareSlide = story.slide
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .accessibilityLabel(L10n.share)
                .accessibilityIdentifier("replayYear.share")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }

    private func playCurrentSlideClip() {
        guard !story.building else { return }
        clipPlayer.play(
            song: story.currentSong,
            slide: story.slide,
            highlightStartMs: story.currentHighlightStartMs)
    }

    private func runClock() async {
        var last = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            let now = Date()
            let delta = min(ReplayYearStoryPlayer.maxTick, max(0, now.timeIntervalSince(last)))
            last = now
            let beats = story.tick(delta)
            if !reduceMotion, let strongest = beats.max() {
                fireHaptic(strongest)
            }
        }
    }

    private func fireHaptic(_ haptic: YearHaptic) {
        let style: UIImpactFeedbackGenerator.FeedbackStyle
        switch haptic {
        case .soft: style = .light
        case .bump: style = .medium
        case .climax: style = .heavy
        }
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    private func storyGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if ReplayYearStoryPlayer.isOnControl(value.startLocation, in: size, layoutDirection: layoutDirection) {
                    return
                }
                if pressStarted == nil {
                    pressStarted = Date()
                    story.held = true
                }
            }
            .onEnded { value in
                defer {
                    pressStarted = nil
                    story.held = false
                }
                if ReplayYearStoryPlayer.isOnControl(value.startLocation, in: size, layoutDirection: layoutDirection) {
                    return
                }
                let dx = value.translation.width
                if abs(dx) > 48 {
                    let forward = layoutDirection == .rightToLeft ? dx > 0 : dx < 0
                    story.step(forward: forward)
                    return
                }
                let elapsed = Date().timeIntervalSince(pressStarted ?? Date())
                if elapsed < 0.28 {
                    story.tap(atX: value.location.x, width: size.width, layoutDirection: layoutDirection)
                }
            }
    }

    private func fittedNineSixteen(in container: CGSize) -> CGSize {
        let aspect: CGFloat = 9 / 16
        let widthByHeight = container.height * aspect
        if widthByHeight <= container.width {
            return CGSize(width: widthByHeight, height: container.height)
        }
        return CGSize(width: container.width, height: container.width / aspect)
    }
}

/// December Home-bar pill badge (`REPLAY'26 ▶`) opening the annual Replay story.
struct ReplayYearButton: View {
    let year: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("REPLAY'\(String(year).suffix(2))")
                    .font(.caption.weight(.black))
                    .tracking(0.6)
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.98, green: 0.18, blue: 0.28), Color(red: 0.62, green: 0.16, blue: 0.88)],
                    startPoint: .leading,
                    endPoint: .trailing),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.replayYearOpen(String(year)))
        .accessibilityIdentifier("home.replayYearButton")
    }
}
