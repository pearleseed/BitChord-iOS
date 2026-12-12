import AVFoundation
import AudioCache
import BitChordCore

extension PlaybackDeck {

    // MARK: - Observation

    func currentItemChanged() {
        let now = player.currentItem
        guard now !== current?.playerItem else { return }
        if let queued, now === queued.playerItem, let previous = current {
            // The queue player advanced by itself.
            current = queued
            self.queued = nil
            hasEnded = false
            pendingSeek = nil
            forgetBuffering()
            unwatch(previous)
            updateActionAtItemEnd()
            onEvent?(self, .advanced(from: previous, next: queued))
        }
    }

    func watch(_ entry: DeckEntry) {
        let key = ObjectIdentifier(entry.playerItem)
        itemObservations[key] = [
            entry.playerItem.observe(\.status, options: [.new]) { [weak self, weak entry] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let entry else { return }
                        self.statusChanged(entry)
                    }
                }
            },
            // Bytes arriving while the player waits are what lets it start (see `startIfBuffered`).
            entry.playerItem.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.startIfBuffered() } }
            }
        ]
        // Bytes arriving are what ends a hold.
        itemObservations[key]?.append(
            entry.playerItem.observe(\.loadedTimeRanges, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.resumeIfBytesArrived() } }
            })
        let center = NotificationCenter.default
        itemNotifications[key] = [
            center.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: entry.playerItem, queue: .main
            ) { [weak self, weak entry] _ in
                MainActor.assumeIsolated {
                    guard let self, let entry else { return }
                    self.playedToEnd(entry)
                }
            },
            center.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: entry.playerItem, queue: .main
            ) { [weak self, weak entry] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                MainActor.assumeIsolated {
                    guard let self, let entry else { return }
                    self.failed(entry, error ?? entry.playerItem.error ?? PlaybackSourceError.noAudioTrack)
                }
            },
            center.addObserver(
                forName: AVPlayerItem.playbackStalledNotification, object: entry.playerItem, queue: .main
            ) { [weak self, weak entry] _ in
                MainActor.assumeIsolated {
                    guard let self, let entry else { return }
                    if entry === self.current { self.rebuffering = true }
                    self.onEvent?(self, .stalled(entry))
                }
            }
        ]
        if entry.playerItem.status != .unknown { statusChanged(entry) }
    }

    func unwatch(_ entry: DeckEntry) {
        let key = ObjectIdentifier(entry.playerItem)
        for observation in itemObservations.removeValue(forKey: key) ?? [] { observation.invalidate() }
        itemNotifications.removeValue(forKey: key)?.forEach(NotificationCenter.default.removeObserver)
    }

    private func statusChanged(_ entry: DeckEntry) {
        guard entry === current || entry === queued else { return }
        switch entry.playerItem.status {
        case .readyToPlay:
            if entry === current {
                attemptPreroll()
                startIfBuffered()
            }
            onEvent?(self, .itemReady(entry))
        case .failed:
            failed(entry, entry.playerItem.error ?? PlaybackSourceError.noAudioTrack)
        default:
            break
        }
    }

    func failed(_ entry: DeckEntry, _ error: Error) {
        guard entry === current || entry === queued else { return }
        if entry === current { failure = error }
        onEvent?(self, .itemFailed(entry, error))
    }

    private func playedToEnd(_ entry: DeckEntry) {
        guard entry === current else { return }
        // With a queued entry and automatic advance on, the queue player is already moving on and
        // `currentItemChanged` reports it; otherwise the deck has stopped at the end.
        if queued != nil, advancesAutomatically { return }
        hasEnded = true
        onEvent?(self, .endedWithoutAdvancing(entry))
    }
}
