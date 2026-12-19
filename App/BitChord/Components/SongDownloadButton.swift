import BitChordCore
import Downloads
import SwiftUI

/// Derived from the shared queue on every update, including downloads started by an album.
enum SongDownloadPhase: Equatable {
    case available
    case queued
    case waitingForWiFi
    case preparing
    case transferring(Double)
    case failed(String)
    case saved

    @MainActor
    static func read(_ song: Song, from service: CollectionsService) -> Self? {
        guard !song.videoId.isEmpty else { return nil }
        if service.isDownloaded(song.videoId) { return .saved }
        guard song.localUri == nil else { return nil }
        switch service.downloadState(song.videoId) {
        case nil: return .available
        case .queued: return service.isWaitingForWiFi ? .waitingForWiFi : .queued
        case .running(let fraction):
            return fraction > 0 ? .transferring(min(fraction, 1)) : .preparing
        case .failed(let reason): return .failed(reason)
        }
    }

    @MainActor
    func perform(_ song: Song, in store: CollectionsStore) {
        switch self {
        case .available, .failed: store.download(song)
        case .queued, .waitingForWiFi, .preparing, .transferring: store.service.cancelDownload(song.videoId)
        case .saved: break
        }
    }

    var label: String {
        switch self {
        case .available: return tr(.download)
        case .queued, .waitingForWiFi:
            return DownloadNotice.queuedRowLabel(waitingForWiFi: self == .waitingForWiFi) + ", " + tr(.cancel)
        case .preparing: return tr(.downloadNotificationTitle) + ", " + tr(.cancel)
        case .transferring(let fraction):
            return [tr(.downloadNotificationTitle), LanguageBundle.percent(Int(fraction * 100)), tr(.cancel)]
                .joined(separator: ", ")
        case .failed(let reason): return reason + ", " + tr(.retry)
        case .saved: return tr(.downloaded)
        }
    }
}

struct SongDownloadButton: View {
    let song: Song
    var tint: Color = .accentColor

    @Environment(AppModel.self) private var model
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        let store = model.collectionsStore
        if let phase = SongDownloadPhase.read(song, from: store.service) {
            Button {
                Haptics.shared.play(.tap)
                phase.perform(song, in: store)
            } label: {
                ZStack {
                    glyph(phase)
                        .transition(reduceMotion ? .identity : .scale(scale: 0.65).combined(with: .opacity))
                }
                .font(.title3.weight(.medium))
                .foregroundStyle(phase == .saved ? Color.primary : tint)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: phase)
            }
            .buttonStyle(.plain)
            .disabled(phase == .saved)
            .accessibilityLabel(phase.label)
            .accessibilityIdentifier("songRow.download")
        }
    }

    @ViewBuilder
    private func glyph(_ phase: SongDownloadPhase) -> some View {
        switch phase {
        case .available:
            Image(systemName: AppSymbol.download)
        case .queued:
            Image(systemName: "arrow.down.circle.dotted")
        case .waitingForWiFi:
            Image(systemName: "wifi.slash")
        case .preparing:
            ring {
                if reduceMotion {
                    Circle().stroke(style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                } else {
                    PreparingArc()
                }
            }
        case .transferring(let fraction):
            ring {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 0.18), value: fraction)
            }
        case .failed:
            Image(systemName: "arrow.clockwise.circle").foregroundStyle(.red)
        case .saved:
            Image(systemName: AppSymbol.downloaded).font(.body)
        }
    }

    private func ring(@ViewBuilder arc: () -> some View) -> some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: 2)
            arc()
            RoundedRectangle(cornerRadius: 1.5).frame(width: 8, height: 8)
        }
        .frame(width: 21, height: 21)
    }

    private struct PreparingArc: View {
        @State private var spinning = false

        var body: some View {
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                .onAppear { spinning = true }
        }
    }
}
