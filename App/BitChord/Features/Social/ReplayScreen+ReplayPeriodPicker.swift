import BitChordCore
import PlaybackQueue
import Replay
import SwiftUI

// MARK: - Parts

/// The three stretches a Replay can cover — months and years, the granularity listening is kept
/// at. Android drew these as a row of chips on a tinted track; the same here, since a system
/// segmented control would not sit on the mesh.
struct ReplayPeriodPicker: View {
    let selected: ReplayPeriod
    let ink: Color
    let dark: Bool
    let onSelect: (ReplayPeriod) -> Void
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        let strip = HStack(spacing: 4) {
            ForEach(ReplayPeriod.allCases, id: \.self) { period in
                let active = period == selected
                Button {
                    onSelect(period)
                } label: {
                    Text(ReplayText.chip(period))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(active ? (dark ? Color.black : Color.white) : ink.opacity(0.75))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            if #available(iOS 26.0, *) {
                                Capsule().fill(active ? ink.opacity(0.92) : .clear)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(active ? ink.opacity(0.92) : .clear)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected] : [])
                .accessibilityIdentifier("replay.period.\(period.rawValue)")
            }
        }
        .padding(3)

        Group {
            if #available(iOS 26.0, *) {
                strip
                    .modifier(
                        ControlSurface(
                            shape: Capsule(),
                            legacy: .ultraThinMaterial,
                            interactive: true,
                            glassStyle: .clear,
                            clearBackdropOpacity: dark ? 0.20 : 0.06
                        )
                    )
                    .modifier(GlassControlGroup(spacing: 4))
            } else {
                strip
                    .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: selected)
    }
}

/// The page's two acts — open the Replay, send the Replay — drawn alike.
struct ReplayActionRow: View {
    let symbol: String
    let title: String
    let ink: Color
    let action: () -> Void

    var body: some View {
        let card = HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.callout.weight(.semibold))
                .frame(width: 18)
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: AppSymbol.chevronRight)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ink.opacity(0.5))
                .flipsForRightToLeftLayoutDirection(true)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)

        Button(action: action) {
            if #available(iOS 26.0, *) {
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                card
                    .modifier(
                        ControlSurface(
                            shape: shape,
                            legacy: .ultraThinMaterial,
                            interactive: true,
                            glassStyle: .clear,
                            clearBackdropOpacity: 0.14
                        )
                    )
                    .contentShape(shape)
            } else {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                card
                    .background(ink.opacity(0.12), in: shape)
                    .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, ReplayMetrics.gutter)
        .padding(.vertical, 18)
    }
}

/// One line of one chart: rank, cover, title, "subtitle · time", plays.
struct ReplayChartRow: View {
    let row: ReplayRow
    let circular: Bool
    let ink: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                ReplayRankBadge(rank: row.rank, quiet: ink.opacity(0.45))
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(
                        [row.subtitle, ReplayText.listening(row.milliseconds)].compactMap { $0 }.joined(
                            separator: " · ")
                    )
                    .font(.subheadline)
                    .foregroundStyle(ink.opacity(0.55))
                    .lineLimit(1)
                }
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                if row.plays > 0 {
                    Text("\(row.plays)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(ink.opacity(0.45))
                        .padding(.leading, 8)
                }
            }
            .padding(.horizontal, ReplayMetrics.gutter)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.rank). \(row.title)")
        .accessibilityIdentifier("replay.row")
    }

    @ViewBuilder
    var cover: some View {
        if circular {
            ReplayCover(url: row.artworkUrl, fallbackText: row.title, size: 48, shape: Circle())
        } else {
            ReplayCover(
                url: row.artworkUrl, fallbackText: row.title, size: 48,
                shape: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

/// "Listening shape": three counts, then when and on which day.
struct ReplayHabits: View {
    let summary: ReplaySummary
    let ink: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr(.listeningShape))
                .font(.title.weight(.heavy))
                .foregroundStyle(ink)
                .padding(.top, 8)
                .padding(.bottom, 14)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                tile(tr(.songs), summary.distinctSongs)
                tile(tr(.artists), summary.distinctArtists)
                tile(tr(.albums), summary.distinctAlbums)
            }
            if let peak = summary.peakHour {
                note(tr(.listenMostAround(ReplayText.hour(peak)))).padding(.top, 10)
            }
            if let day = summary.busiestDay {
                note(tr(.biggestDayNote(ReplayText.day(day), ReplayText.listening(summary.busiestDayMs)))).padding(
                    .top, 6)
            }
        }
        .padding(.horizontal, ReplayMetrics.gutter)
        .accessibilityIdentifier("replay.habits")
    }

    private func tile(_ label: String, _ value: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.title.weight(.heavy))
                .foregroundStyle(ink)
            Text(label)
                .font(.caption2)
                .tracking(1)
                .foregroundStyle(ink.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(ink.opacity(0.6))
    }
}

/// Nothing to show yet for this stretch.
struct ReplayEmptyState: View {
    let period: ReplayPeriod
    let ink: Color

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: AppSymbol.clock)
                .font(.largeTitle)
                .foregroundStyle(ink.opacity(0.4))
            Text(tr(.notEnoughListening))
                .font(.title3.weight(.semibold))
                .foregroundStyle(ink)
                .padding(.top, 16)
            Text(period == .thisMonth ? tr(.notEnoughThisMonth) : tr(.replayEmptyDescription))
                .font(.subheadline)
                .foregroundStyle(ink.opacity(0.6))
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 36)
        .padding(.vertical, 48)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("replay.empty")
    }
}
