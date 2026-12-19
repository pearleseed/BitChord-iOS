import BitChordCore
import Charts
import Replay
import SwiftUI
import Theming

/// Time-of-day and weekend context driving the Home Discover banner.
struct HomeDiscoverContext: Equatable, Sendable {
    enum Slot: String, Sendable {
        case morning, afternoon, evening, night, weekend
    }

    let slot: Slot
    let titleKey: String
    let subtitleKey: String

    var title: String { BrowseStrings.tr(titleKey) }
    var subtitle: String { BrowseStrings.tr(subtitleKey) }

    static func current(date: Date = Date(), calendar: Calendar = .current) -> Self {
        let weekday = calendar.component(.weekday, from: date)
        let hour = calendar.component(.hour, from: date)
        if (weekday == 1 || weekday == 7) && (9...20).contains(hour) {
            return Self(
                slot: .weekend,
                titleKey: "home_discover_weekend_title",
                subtitleKey: "home_discover_weekend_subtitle")
        }
        switch hour {
        case 5...11:
            return Self(
                slot: .morning,
                titleKey: "home_discover_morning_title",
                subtitleKey: "home_discover_morning_subtitle")
        case 12...16:
            return Self(
                slot: .afternoon,
                titleKey: "home_discover_afternoon_title",
                subtitleKey: "home_discover_afternoon_subtitle")
        case 17...21:
            return Self(
                slot: .evening,
                titleKey: "home_discover_evening_title",
                subtitleKey: "home_discover_evening_subtitle")
        default:
            return Self(
                slot: .night,
                titleKey: "home_discover_night_title",
                subtitleKey: "home_discover_night_subtitle")
        }
    }

    /// Selects a deduplicated Surprise Me queue prioritizing tracks not in `recentIDs`.
    static func surpriseQueue<G: RandomNumberGenerator>(
        from shelves: [HomeShelf],
        recentIDs: Set<String>,
        limit: Int = 20,
        using generator: inout G
    ) -> [Song] {
        var seen = Set<String>()
        var fresh: [Song] = []
        var familiar: [Song] = []
        for shelf in shelves where !HomeVisibility.isRecentsShelf(shelf) {
            for item in shelf.items {
                guard let song = item.shelfSong, seen.insert(song.videoId).inserted else { continue }
                if recentIDs.contains(song.videoId) {
                    familiar.append(song)
                } else {
                    fresh.append(song)
                }
            }
        }
        fresh.shuffle(using: &generator)
        familiar.shuffle(using: &generator)
        return Array((fresh + familiar).prefix(max(0, limit)))
    }

    static func surpriseQueue(from shelves: [HomeShelf], recentIDs: Set<String>, limit: Int = 20) -> [Song] {
        var generator = SystemRandomNumberGenerator()
        return surpriseQueue(from: shelves, recentIDs: recentIDs, limit: limit, using: &generator)
    }
}

/// BitChord's featured time-of-day discovery card with artwork-adaptive tint.
struct HomeDiscoverBanner: View {
    let context: HomeDiscoverContext
    let previewArtwork: String?
    let onSurprise: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var tint = ArtworkTintModel(cache: .shared)

    private var artworkURL: URL? { previewArtwork.flatMap(URL.init(string:)) }

    var body: some View {
        let scheme = ThemeColorScheme.matching(colorScheme)
        let palette = tint.palette(for: artworkURL, scheme: scheme)
        let accent = palette == .untinted(scheme) ? AppTheme.prominentAction : palette.accent.color
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let stroke = AppTheme.borderStroke(accent.opacity(0.28), contrast: contrast)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(BrowseStrings.discoverEyebrow)
                    .font(.caption.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(accent)
                Text(context.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(context.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button(action: onSurprise) {
                    Label(BrowseStrings.surpriseMe, systemImage: AppSymbol.play)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.prominentAction)
                .buttonBorderShape(.capsule)
                .padding(.top, 4)
                .accessibilityIdentifier("home.surpriseMe")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CroppedArtwork(raw: previewArtwork, pixels: ArtworkSize.card, width: 92, cornerRadius: 14)
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [accent.opacity(colorScheme == .dark ? 0.28 : 0.18), accent.opacity(0.03)],
                startPoint: .topLeading, endPoint: .bottomTrailing),
            in: shape
        )
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.bottom, BrowseMetrics.shelfBottom)
        .animation(
            tint.fade(for: artworkURL, reduceAnimation: settings.reduceAnimation || reduceMotion)
                .map { .easeInOut(duration: $0) },
            value: palette
        )
        .task(id: artworkURL) { await tint.load(artworkURL, artPixels: ArtworkSize.card) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.discoverBanner")
    }
}

/// Compact 7-day listening activity chart built from stored Replay daily buckets.
struct HomeWeeklyHighlightsCard: View {
    let highlights: ReplayWeeklyHighlights

    @Environment(\.colorSchemeContrast) private var contrast

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "E"
        return formatter
    }()

    private func dayLabel(_ date: Date) -> String {
        let formatter = Self.dayFormatter
        formatter.locale = LanguageBundle.locale
        return formatter.string(from: date)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: contrast)
        VStack(alignment: .leading, spacing: 12) {
            header
            chart
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.bottom, BrowseMetrics.shelfBottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.weeklyHighlights")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(BrowseStrings.weeklyEyebrow)
                    .font(.caption.weight(.bold))
                    .tracking(1.0)
                    .foregroundStyle(AppTheme.prominentAction)
                Text(BrowseStrings.weeklyTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(BrowseStrings.weeklyMinutes(highlights.totalMinutes))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                let caption =
                    highlights.peakDay.map { BrowseStrings.weeklyPeak(dayLabel($0.date)) }
                    ?? BrowseStrings.weeklyActiveDays(highlights.activeDays)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var chart: some View {
        Chart(highlights.days) { day in
            let isPeak = highlights.peakDay?.dayKey == day.dayKey && day.milliseconds > 0
            BarMark(
                x: .value(BrowseStrings.weeklyAxisDay, dayLabel(day.date)),
                y: .value(BrowseStrings.weeklyAxisMinutes, Double(day.milliseconds) / 60_000.0)
            )
            .cornerRadius(5)
            .foregroundStyle(isPeak ? AppTheme.prominentAction : AppTheme.prominentAction.opacity(0.38))
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic) { _ in
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 84)
    }
}
