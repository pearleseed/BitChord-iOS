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
    nonisolated static let muteDefaultsKey = "replay.year.muted"
    nonisolated static let highlightConcurrency = 3
    nonisolated static let buildMaxWait: Duration = .milliseconds(2_500)
    nonisolated static let backZone = 0.32
    nonisolated static let maxTick: TimeInterval = 0.25

    let year: ReplayYear
    let pageDuration: TimeInterval
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var highlightLoadTask: Task<Void, Never>?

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
    /// Combined pause state for clip audio: holding a finger, showing a sheet, or suspending
    /// (background/VoiceOver) all hold the clip without clobbering one another.
    var isClipHeld: Bool { held || paused || suspended }
    var isRunning: Bool { !building && !isClipHeld }
    var currentSong: Song? { year.clips[slide] }

    var currentHighlightStartMs: Int64 {
        guard let song = currentSong else { return 0 }
        if let known = highlights[song.videoId] { return known.startMs }
        return HighlightLocator.fallbackMs(durationMs: Int64(song.durationMillis))
    }

    /// Starts resolving highlight start positions in the background (concurrency 3), gating
    /// `building` ONLY on the first card's clip up to `buildTimeout` (matching Android's
    /// `BUILD_MAX_MS`) so later slow lookups never block opening the story.
    func startLoadingHighlights(
        using locator: ReplayHighlights,
        buildTimeout: Duration = ReplayYearStoryPlayer.buildMaxWait
    ) async {
        highlightLoadTask?.cancel()
        var orderedSongs: [Song] = []
        var seen: Set<String> = []
        for slide in year.slides {
            if let song = year.clips[slide], seen.insert(song.videoId).inserted {
                orderedSongs.append(song)
            }
        }
        guard !orderedSongs.isEmpty else {
            building = false
            return
        }

        let firstSong = year.slides.first.flatMap { year.clips[$0] }
        let remainingSongs = orderedSongs.filter { $0.videoId != firstSong?.videoId }

        building = true

        // Kick off remaining slides concurrently in the background (up to highlightConcurrency).
        highlightLoadTask = Task { [weak self] in
            guard !remainingSongs.isEmpty else { return }
            var index = 0
            await withTaskGroup(of: (String, HighlightStart).self) { group in
                while index < min(Self.highlightConcurrency, remainingSongs.count) {
                    let song = remainingSongs[index]
                    index += 1
                    group.addTask {
                        let start = await locator.start(for: song)
                        return (song.videoId, start)
                    }
                }
                while let (videoId, start) = await group.next() {
                    guard let self, !Task.isCancelled else { return }
                    self.highlights[videoId] = start
                    if index < remainingSongs.count, !Task.isCancelled {
                        let song = remainingSongs[index]
                        index += 1
                        group.addTask {
                            let nextStart = await locator.start(for: song)
                            return (song.videoId, nextStart)
                        }
                    }
                }
            }
        }

        // Gate the building overlay ONLY on card 1 (or timeout) without waiting on slow lookups.
        if let firstSong {
            let firstTask = Task { await locator.start(for: firstSong) }
            let winner: HighlightStart? = await raceFirstHighlight(firstTask, timeout: buildTimeout)
            guard !Task.isCancelled else {
                firstTask.cancel()
                cancelHighlightLoading()
                building = false
                return
            }
            if let winner {
                highlights[firstSong.videoId] = winner
            } else {
                // If card 1 finishes after the build gate, still record it in the background.
                let previousTask = highlightLoadTask
                highlightLoadTask = Task { [weak self] in
                    await withTaskCancellationHandler {
                        let late = await firstTask.value
                        if let self, !Task.isCancelled {
                            self.highlights[firstSong.videoId] = late
                        }
                        await previousTask?.value
                    } onCancel: {
                        firstTask.cancel()
                        previousTask?.cancel()
                    }
                }
            }
        }
        building = false
    }

    private func raceFirstHighlight(
        _ firstTask: Task<HighlightStart, Never>,
        timeout: Duration
    ) async -> HighlightStart? {
        final class Once {
            var done = false
        }
        let once = Once()
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: timeout)
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    await timeoutTask.value
                    guard !once.done else { return }
                    once.done = true
                    continuation.resume(returning: nil)
                }
                Task { @MainActor in
                    let result = await firstTask.value
                    timeoutTask.cancel()
                    guard !once.done else { return }
                    once.done = true
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            timeoutTask.cancel()
            firstTask.cancel()
        }
    }

    func cancelHighlightLoading() {
        highlightLoadTask?.cancel()
        highlightLoadTask = nil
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
        let onTopButtons = fromTrailing <= 120 && point.y <= 80
        let onShare = fromTrailing <= 76 && point.y >= size.height - 76
        return onTopButtons || onShare
    }
}

/// Full-screen 9:16 annual Replay story viewer with isolated clip playback and modal share sheet.
struct ReplayYearStories: View {
    let year: ReplayYear
    let highlights: ReplayHighlights?
    let mainPlayer: PlayerController?
    let makeClipPlayer: () -> YearClipPlayer
    let photoSaver: ReplayPhotoSaver
    let onClose: () -> Void

    @State private var clipPlayer: YearClipPlayer?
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
        makeClipPlayer: @escaping () -> YearClipPlayer,
        photoSaver: @escaping ReplayPhotoSaver = ReplayPhotos.live,
        onClose: @escaping () -> Void
    ) {
        self.year = year
        self.highlights = highlights
        self.mainPlayer = mainPlayer
        self.makeClipPlayer = makeClipPlayer
        self.photoSaver = photoSaver
        self.onClose = onClose
        _story = State(initialValue: ReplayYearStoryPlayer(year: year))
    }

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
        self.makeClipPlayer = { clipPlayer }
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
            let player = clipPlayer ?? makeClipPlayer()
            clipPlayer = player
            story.suspended = voiceOver || scenePhase != .active
            player.setHeld(story.isClipHeld)
            player.setMuted(story.muted)
            player.beginStory(with: mainPlayer)
            if let highlights {
                await story.startLoadingHighlights(using: highlights)
            }
            guard !Task.isCancelled else { return }
            playCurrentSlideClip()
            await runClock()
        }
        .onDisappear {
            story.cancelHighlightLoading()
            clipPlayer?.endStory(with: mainPlayer)
        }
        .onChange(of: story.current) { _, _ in
            playCurrentSlideClip()
        }
        .onChange(of: story.muted) { _, muted in
            clipPlayer?.setMuted(muted)
        }
        .onChange(of: story.isClipHeld) { _, isHeld in
            clipPlayer?.setHeld(isHeld)
        }
        .onChange(of: shareSlide != nil) { _, presenting in
            story.paused = presenting
        }
        .onChange(of: scenePhase) { _, phase in
            story.suspended = voiceOver || phase != .active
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
                Text(tr(.replayYearBuilding))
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
                HStack(spacing: 10) {
                    Button {
                        story.toggleMuted()
                    } label: {
                        hudButtonGlyph(
                            story.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", font: .callout.weight(.semibold)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(story.muted ? tr(.replayYearUnmute) : tr(.replayYearMute))
                    .accessibilityIdentifier("replayYear.mute")

                    Button(action: onClose) {
                        hudButtonGlyph("xmark", font: .callout.weight(.bold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr(.close))
                    .accessibilityIdentifier("replayYear.close")
                }
                .modifier(GlassControlGroup(spacing: 10))
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            Spacer()

            HStack {
                Spacer()
                Button {
                    shareSlide = story.slide
                } label: {
                    hudButtonGlyph("square.and.arrow.up", font: .body.weight(.semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.share))
                .accessibilityIdentifier("replayYear.share")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func hudButtonGlyph(_ symbol: String, font: Font) -> some View {
        let icon = Image(systemName: symbol)
            .font(font)
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
        if #available(iOS 26.0, *) {
            icon
                .modifier(
                    ControlSurface(
                        shape: Circle(),
                        legacy: .ultraThinMaterial,
                        interactive: true,
                        glassStyle: .clear,
                        clearBackdropOpacity: 0.30
                    )
                )
                .contentShape(Circle())
        } else {
            icon.background(.black.opacity(0.35), in: Circle())
        }
    }

    private func playCurrentSlideClip() {
        guard !story.building else { return }
        clipPlayer?.play(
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
                guard !story.building else { return }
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
                guard !story.building else { return }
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
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let label = HStack(spacing: 5) {
            Text("REPLAY'\(String(year).suffix(2))")
                .font(.caption.weight(.black))
                .tracking(0.6)
            Image(systemName: "play.fill")
                .font(.caption2.weight(.bold))
        }
        if #available(iOS 26.0, *), !reduceTransparency, settings?.reduceDynamicBlur != true {
            Button(action: action) {
                label.foregroundStyle(.white)
            }
            .buttonStyle(.glassProminent)
            .tint(AppTheme.accentRed)
            .accessibilityLabel(tr(.replayYearOpen(String(year))))
            .accessibilityIdentifier("home.replayYearButton")
        } else {
            Button(action: action) {
                label
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        LinearGradient(
                            colors: [
                                Color(red: 0.98, green: 0.18, blue: 0.28), Color(red: 0.62, green: 0.16, blue: 0.88)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.replayYearOpen(String(year))))
            .accessibilityIdentifier("home.replayYearButton")
        }
    }
}
