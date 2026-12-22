import BitChordCore
import Foundation
import os

/// Anonymous stage timings for development builds. No track or account identifiers.
nonisolated struct LoadingTrace: Sendable {
    #if DEBUG
        @TaskLocal static var startup: LoadingTrace?
        private static let log = Logger(subsystem: "BitChord", category: "Loading")
        private let attempt = UUID()
        private let start = MonotonicClock.uptimeSeconds()
    #endif

    func mark(_ stage: StaticString) {
        #if DEBUG
            let ms = Int((MonotonicClock.uptimeSeconds() - start) * 1000)
            Self.log.debug(
                "\(attempt.uuidString, privacy: .public) \(String(describing: stage), privacy: .public) \(ms)ms")
        #endif
    }
}
