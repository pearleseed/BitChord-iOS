import Foundation
import Observation
import UIKit

// T50 feasibility prototype (upstream WearBridge.kt / WatchOutputState.kt).
// Kept isolated from WatchConnectivity and widget/app shipping paths while watchOS target
// provisioning and signing remain outside scope.

/// Read-only playback snapshot shaped for a paired watch companion, derived from T05's
/// ``NowPlayingSnapshot`` with local file paths, remote URLs, and credentials stripped.
struct CompanionSnapshot: Codable, Hashable, Sendable {
    static let maxArtworkPixels: CGFloat = 240
    static let maxArtworkBytes = 48 * 1024

    var sequence: Int
    var videoId: String
    var title: String
    var artist: String
    var albumName: String?
    var isPlaying: Bool
    var isLiked: Bool
    var shuffleEnabled: Bool
    var repeatMode: String
    var hasNext: Bool
    var hasPrevious: Bool
    var positionMs: Int64
    var durationMs: Int64
    var updatedAt: Date

    static func accept(sequence: Int, lastApplied: Int) -> Bool {
        sequence > lastApplied
    }

    static func from(_ widgetSnapshot: NowPlayingSnapshot, sequence: Int) -> CompanionSnapshot {
        CompanionSnapshot(
            sequence: sequence,
            videoId: widgetSnapshot.videoId,
            title: widgetSnapshot.title,
            artist: widgetSnapshot.artist,
            albumName: widgetSnapshot.albumName,
            isPlaying: widgetSnapshot.isPlaying,
            isLiked: widgetSnapshot.isLiked,
            shuffleEnabled: widgetSnapshot.shuffleEnabled,
            repeatMode: widgetSnapshot.repeatMode,
            hasNext: widgetSnapshot.hasNext,
            hasPrevious: widgetSnapshot.hasPrevious,
            positionMs: widgetSnapshot.positionMs,
            durationMs: widgetSnapshot.durationMs,
            updatedAt: widgetSnapshot.updatedAt
        )
    }

    static func encodeArtwork(
        _ image: UIImage,
        maxPixels: CGFloat = maxArtworkPixels,
        maxBytes: Int = maxArtworkBytes
    ) -> Data? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0, maxPixels > 0, maxBytes > 0 else { return nil }
        let longestSide = max(pixelWidth, pixelHeight)
        let scale = min(1, maxPixels / longestSide)
        let target = CGSize(
            width: max(1, min(maxPixels, (pixelWidth * scale).rounded())),
            height: max(1, min(maxPixels, (pixelHeight * scale).rounded()))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        for quality in [0.75, 0.55, 0.35, 0.2] as [CGFloat] {
            if let data = scaled.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
}

/// Companion-sized JPEG artwork payload tied to a track ID and snapshot sequence.
struct CompanionArtworkPacket: Equatable, Sendable {
    var sequence: Int
    var videoId: String
    var jpegData: Data
}

extension WidgetTransportAction: Codable {}

/// Idempotent transport action sent from a companion peer.
struct CompanionCommand: Codable, Hashable, Sendable {
    var commandId: String
    var action: WidgetTransportAction
}

/// Watch-side state that rejects stale snapshots and out-of-order artwork packets.
@MainActor
@Observable
final class CompanionWatchState {
    private(set) var lastAppliedSequence = 0
    private(set) var snapshot: CompanionSnapshot?
    private(set) var artworkData: Data?
    private(set) var artworkSequence = 0
    @ObservationIgnored private var trackStartSequence = 0

    @discardableResult
    func apply(_ incoming: CompanionSnapshot) -> Bool {
        guard CompanionSnapshot.accept(sequence: incoming.sequence, lastApplied: lastAppliedSequence) else {
            return false
        }
        lastAppliedSequence = incoming.sequence
        if incoming.videoId != snapshot?.videoId {
            trackStartSequence = incoming.sequence
            artworkData = nil
            artworkSequence = 0
        }
        snapshot = incoming
        return true
    }

    @discardableResult
    func applyArtwork(_ packet: CompanionArtworkPacket) -> Bool {
        guard !packet.jpegData.isEmpty,
            packet.jpegData.count <= CompanionSnapshot.maxArtworkBytes,
            let current = snapshot,
            packet.videoId == current.videoId,
            packet.sequence >= trackStartSequence,
            packet.sequence > artworkSequence
        else {
            return false
        }
        artworkData = packet.jpegData
        artworkSequence = packet.sequence
        return true
    }
}

/// Bounded FIFO deduplicator rejecting blank or previously seen command identifiers.
struct CompanionCommandDeduplicator: Sendable {
    let capacity: Int
    private var ring: [String] = []
    private var seen: Set<String> = []

    init(capacity: Int = 128) {
        self.capacity = max(1, capacity)
    }

    mutating func accept(_ commandId: String) -> Bool {
        let normalized = commandId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !seen.contains(normalized) else { return false }
        if ring.count >= capacity {
            let evicted = ring.removeFirst()
            seen.remove(evicted)
        }
        ring.append(normalized)
        seen.insert(normalized)
        return true
    }
}

/// In-memory bridge connecting ``PlayerController`` to a simulated ``CompanionWatchState``.
@MainActor
@Observable
final class SimulatedCompanionBridge {
    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored let watchState: CompanionWatchState
    var isConnected: Bool
    @ObservationIgnored private var deduplicator: CompanionCommandDeduplicator
    @ObservationIgnored private var nextSequence = 1
    @ObservationIgnored private var bufferedSnapshot: CompanionSnapshot?

    init(
        player: PlayerController,
        watchState: CompanionWatchState? = nil,
        isConnected: Bool = true,
        commandCapacity: Int = 128
    ) {
        let resolvedWatchState = watchState ?? CompanionWatchState()
        self.player = player
        self.watchState = resolvedWatchState
        self.isConnected = isConnected
        self.deduplicator = CompanionCommandDeduplicator(capacity: commandCapacity)
        self.nextSequence = max(1, resolvedWatchState.lastAppliedSequence + 1)
    }

    @discardableResult
    func publishCurrentSnapshot(defaults: UserDefaults? = nil, now: Date = Date()) -> CompanionSnapshot? {
        guard let widgetSnapshot = WidgetSnapshotObserver.snapshot(of: player, now: now) else {
            return nil
        }
        if let defaults {
            var stored = widgetSnapshot
            if let existing = NowPlayingSnapshot.load(from: defaults),
                existing.videoId == stored.videoId,
                existing.artworkURL == stored.artworkURL
            {
                stored.artworkFileName = existing.artworkFileName
            }
            stored.save(to: defaults)
        }
        let sequence = nextSequence
        nextSequence += 1
        let snapshot = CompanionSnapshot.from(widgetSnapshot, sequence: sequence)
        if isConnected {
            bufferedSnapshot = nil
            watchState.apply(snapshot)
        } else {
            bufferedSnapshot = snapshot
        }
        return snapshot
    }

    @discardableResult
    func reconnect() -> Bool {
        isConnected = true
        guard let buffered = bufferedSnapshot else { return false }
        bufferedSnapshot = nil
        return watchState.apply(buffered)
    }

    @discardableResult
    func receive(_ command: CompanionCommand, defaults: UserDefaults? = nil) -> Bool {
        guard deduplicator.accept(command.commandId) else { return false }
        WidgetTransport.perform(command.action, player: player, defaults: defaults, reloadWidgets: false)
        publishCurrentSnapshot(defaults: defaults)
        return true
    }
}
