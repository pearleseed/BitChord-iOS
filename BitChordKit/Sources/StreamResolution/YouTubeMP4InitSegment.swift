import BitChordCore
import Foundation

/// Forwarding shim preserving `YouTubeMP4InitSegment` API over `BitChordCore.FragmentedMP4Durations`.
public enum YouTubeMP4InitSegment {
    @discardableResult
    public static func patchDurations(in data: inout Data) -> Int {
        FragmentedMP4Durations.patchDurations(in: &data)
    }

    public static func isMP4(_ data: Data) -> Bool {
        FragmentedMP4Durations.isMP4(data)
    }
}
