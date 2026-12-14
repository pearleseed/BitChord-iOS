import BitChordCore
import InnerTube
import Observation
import SwiftUI
import Theming

/// On-demand loader for read-only song facts and credits.
///
/// Tracks `requestGeneration` and `activeVideoId` so late replies from an earlier track or retry
/// are discarded, and never reads or mutates playback queue state.
@MainActor
@Observable
final class SongInfoLoader {
    private(set) var state: LoadState<SongInfo> = .loading
    private(set) var activeVideoId: String?
    @ObservationIgnored private var requestGeneration = 0

    func load(videoId: String, using fetch: (String) async throws -> SongInfo) async {
        requestGeneration += 1
        let generation = requestGeneration
        activeVideoId = videoId
        state = .loading

        do {
            let info = try await fetch(videoId)
            guard generation == requestGeneration, activeVideoId == videoId else { return }
            state = .success(info)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, activeVideoId == videoId else { return }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            state = .error(message.isEmpty ? L10n.songInfoLoadFailed : message)
        }
    }

    func retry(using fetch: (String) async throws -> SongInfo) async {
        guard let videoId = activeVideoId, !videoId.isEmpty else { return }
        await load(videoId: videoId, using: fetch)
    }
}

/// Inline panel inside `SongActionsSheet` displaying editorial song facts, engagement metrics, and
/// grouped role credits without mixing in technical stream telemetry.
struct SongInfoPanel: View {
    let song: Song
    let accent: Color
    let divider: Color
    var onBack: (() -> Void)?
    var fetchInfo: ((String) async throws -> SongInfo)?

    @Environment(AppModel.self) private var model
    @State private var loader = SongInfoLoader()

    private var resolvedFetch: (String) async throws -> SongInfo {
        fetchInfo ?? { [repository = model.repository] videoId in
            try await repository.songInfo(videoId: videoId)
        }
    }

    private var headerSubtitle: String {
        let title = resolvedTitle
        let artist = resolvedArtist
        if !title.isEmpty && !artist.isEmpty { return "\(title) · \(artist)" }
        return !title.isEmpty ? title : artist
    }

    private var resolvedTitle: String {
        let fallback = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let loaded = loader.state.value?.title.trimmingCharacters(in: .whitespacesAndNewlines), !loaded.isEmpty {
            return fallback.isEmpty ? loaded : fallback
        }
        return fallback
    }

    private var resolvedArtist: String {
        let fallback = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if let loaded = loader.state.value?.artist.trimmingCharacters(in: .whitespacesAndNewlines), !loaded.isEmpty {
            return fallback.isEmpty ? loaded : fallback
        }
        return fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetPanelHeader(
                title: L10n.songInfo, subtitle: headerSubtitle.isEmpty ? nil : headerSubtitle, onBack: onBack)
            SheetDivider(color: divider)

            switch loader.state {
            case .loading:
                loadingBody
            case .error(let message):
                errorBody(message: message)
            case .success(let info):
                contentBody(info: info)
            }
        }
        .task(id: song.videoId) {
            await loader.load(videoId: song.videoId, using: resolvedFetch)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.songInfo")
    }

    private var loadingBody: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(accent)
            Text(L10n.songInfoLoading)
                .font(CollectionsType.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("songInfo.loading")
    }

    private func errorBody(message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(message)
                    .font(CollectionsType.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await loader.retry(using: resolvedFetch) }
            } label: {
                Text(L10n.retry)
                    .font(CollectionsType.title)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .tint(accent)
            .accessibilityIdentifier("songInfo.retry")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
    }

    @ViewBuilder
    private func contentBody(info: SongInfo) -> some View {
        let unavailable = L10n.songInfoUnavailable
        let albumText = nonBlank(info.album) ?? nonBlank(song.albumName) ?? unavailable
        let releaseText = nonBlank(info.releaseDate) ?? unavailable
        let locale = LanguageBundle.locale

        factRow(label: L10n.songInfoAlbum, value: albumText, identifier: "songInfo.album")
        factRow(label: L10n.songInfoReleaseDate, value: releaseText, identifier: "songInfo.releaseDate")
        factRow(
            label: L10n.songInfoViews,
            value: SongFacts.metricLabel(count: info.viewCount, unavailable: unavailable, locale: locale),
            identifier: "songInfo.views"
        )
        factRow(
            label: L10n.songInfoLikes,
            value: SongFacts.metricLabel(count: info.likeCount, unavailable: unavailable, locale: locale),
            identifier: "songInfo.likes"
        )
        factRow(
            label: L10n.songInfoComments,
            value: SongFacts.metricLabel(count: info.commentCount, unavailable: unavailable, locale: locale),
            identifier: "songInfo.comments"
        )

        SheetDivider(color: divider, vertical: 6)
        SheetHeading(text: L10n.songInfoCredits)

        if info.creditGroups.isEmpty {
            Text(L10n.songInfoNoCredits)
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .accessibilityIdentifier("songInfo.noCredits")
        } else {
            ForEach(Array(info.creditGroups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.role)
                        .font(CollectionsType.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(group.names.joined(separator: ", "))
                        .font(CollectionsType.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("songInfo.creditGroup")
            }
        }
    }

    private func factRow(label: String, value: String, identifier: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(value)
                    .font(CollectionsType.body.monospacedDigit())
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(CollectionsType.body.monospacedDigit())
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func nonBlank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
