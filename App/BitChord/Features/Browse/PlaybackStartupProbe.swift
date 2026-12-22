#if DEBUG
    import BitChordCore
    import SwiftUI

    /// Keep the same twenty live hits across both passes, presenting one real row per tap.
    /// Time in-process so XCTest's waits for app idleness cannot inflate the measurement.
    struct PlaybackStartupProbe: View {
        @Environment(AppModel.self) private var model
        @State private var sample: [Song] = []
        @State private var index = 0
        @State private var trace = LoadingTrace()
        @State private var tapped: TimeInterval?
        @State private var elapsed: TimeInterval?
        @State private var status = "Loading signed-out search results"

        var body: some View {
            VStack {
                if sample.isEmpty {
                    Text(status)
                } else {
                    let song = sample[index]
                    Text(song.videoId).accessibilityIdentifier("startup.id")
                    SongRow(song: song) {
                        trace = LoadingTrace()
                        trace.mark("tap")
                        tapped = MonotonicClock.uptimeSeconds()
                        BrowseNavigator(app: model).playSearchHit(song)
                    }
                    if let elapsed {
                        Text(String(elapsed)).accessibilityIdentifier("startup.elapsed")
                    }
                    Button("Next") {
                        tapped = nil
                        elapsed = nil
                        index = (index + 1) % sample.count
                    }
                    .accessibilityIdentifier("startup.next")
                }
            }
            .task { await loadSample() }
            .onChange(of: model.player.position) { previous, position in
                let player = model.player
                guard let tapped, elapsed == nil, position > 0, position > previous,
                    let current = player.currentSong, current.videoId == sample[index].videoId,
                    let item = player.engine.currentItem,
                    PlaybackSourceFactory.baseItemID(item.id) == PlayerController.itemID(for: current)
                else { return }
                trace.mark("position advanced")
                elapsed = MonotonicClock.uptimeSeconds() - tapped
            }
        }

        private func loadSample() async {
            guard !model.accounts.isSignedIn, model.accounts.activeAccountId == nil else {
                status = "Requires a signed-out simulator"
                return
            }
            var pool: [Song] = []
            var seen = Set<String>()
            do {
                for query in ["Daft Punk", "Taylor Swift", "Arijit Singh", "The Weeknd", "Billie Eilish"] {
                    let hits = try await model.repository.search(query: query, filter: .songs)
                    for song in hits.compactMap(\.song) where !song.isVideo && seen.insert(song.videoId).inserted {
                        pool.append(song)
                    }
                }
                guard pool.count >= 20 else {
                    status = "Only \(pool.count) unique search hits"
                    return
                }
                var generator = SeededGenerator()
                _ = await model.audioCache?.clear()
                sample = Array(pool.shuffled(using: &generator).prefix(20))
            } catch {
                status = error.localizedDescription
            }
        }

        private struct SeededGenerator: RandomNumberGenerator {
            var seed: UInt64 = 20_261_213
            mutating func next() -> UInt64 {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return seed
            }
        }
    }
#endif
