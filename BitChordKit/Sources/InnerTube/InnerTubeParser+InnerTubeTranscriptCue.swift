import BitChordCore
import Foundation

/// One timed line of a YouTube caption transcript.
public struct InnerTubeTranscriptCue: Hashable, Sendable {
    public var startMs: Int64
    public var text: String

    public init(startMs: Int64, text: String) {
        self.startMs = startMs
        self.text = text
    }
}

extension Array {
    /// Kotlin's `getOrNull`.
    func element(at index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
