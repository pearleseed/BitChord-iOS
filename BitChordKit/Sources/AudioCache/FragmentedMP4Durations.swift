import BitChordCore
import Foundation

/// Holds back the opening of a stream until its init segment can be patched (see
/// ``FragmentedMP4Durations``), then releases it, patched or not, and passes everything after it
/// straight through.
struct InitSegmentGate {
    private var buffer = Data()
    private(set) var isOpen = false

    /// The bytes ready to go on, or nil while the opening is still being held. `patch` runs on
    /// the complete init segment before it is released.
    mutating func feed(_ piece: Data, patch: (inout Data) -> Int = { _ in 0 }) -> Data? {
        if isOpen { return piece }
        buffer.append(piece)
        switch FragmentedMP4Durations.scan(buffer) {
        case .needMore:
            return nil
        case .notApplicable:
            break
        case .initSegment:
            _ = patch(&buffer)
        }
        return release()
    }

    /// Whatever is still held, for a stream that ended before the opening was complete.
    mutating func release() -> Data {
        isOpen = true
        defer { buffer = Data() }
        return buffer
    }
}
