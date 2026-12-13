import Foundation

/// One server move in InnerTube's `ACTION_MOVE_VIDEO_BEFORE` terms.
public struct PlaylistMove: Hashable, Sendable {
    public var setVideoId: String
    /// The entry before which `setVideoId` should be placed, or `nil` to move to the end.
    public var movedSetVideoIdSuccessor: String?

    public init(setVideoId: String, movedSetVideoIdSuccessor: String?) {
        self.setVideoId = setVideoId
        self.movedSetVideoIdSuccessor = movedSetVideoIdSuccessor
    }
}

/// Computes minimal sequential `ACTION_MOVE_VIDEO_BEFORE` edits from playlist `setVideoId` lists.
public enum PlaylistMoves {
    /// Minimum number of moves needed to transform `original` into `desired`.
    public static func moveCount(original: [String], desired: [String]) -> Int {
        plan(original: original, desired: desired).count
    }

    /// Emits sequential moves keyed strictly by unique `setVideoId` values around a Longest Increasing
    /// Subsequence of `desired` indices.
    ///
    /// Moving back-to-front over `desired` guarantees every element already placed (or kept in the LIS)
    /// sits in its final relative order when the preceding element is moved immediately before it.
    public static func plan(original: [String], desired: [String]) -> [PlaylistMove] {
        guard original.count == desired.count, !original.isEmpty, original != desired else { return [] }

        var desiredIndex: [String: Int] = Dictionary(minimumCapacity: desired.count)
        for (index, id) in desired.enumerated() {
            guard desiredIndex.updateValue(index, forKey: id) == nil else { return [] }
        }

        var mapped = [Int]()
        mapped.reserveCapacity(original.count)
        var seenOriginal = Set<String>()
        for id in original {
            guard seenOriginal.insert(id).inserted, let target = desiredIndex[id] else { return [] }
            mapped.append(target)
        }

        let stableDesiredIndices = longestIncreasingSubsequenceValues(in: mapped)
        var moves: [PlaylistMove] = []
        moves.reserveCapacity(desired.count - stableDesiredIndices.count)

        for index in stride(from: desired.count - 1, through: 0, by: -1) {
            guard !stableDesiredIndices.contains(index) else { continue }
            let successor = index + 1 < desired.count ? desired[index + 1] : nil
            moves.append(PlaylistMove(setVideoId: desired[index], movedSetVideoIdSuccessor: successor))
        }
        return moves
    }

    private static func longestIncreasingSubsequenceValues(in values: [Int]) -> Set<Int> {
        let count = values.count
        guard count > 0 else { return [] }

        var tailIndices: [Int] = []
        tailIndices.reserveCapacity(count)
        var previous = [Int](repeating: -1, count: count)

        for index in 0..<count {
            let candidate = values[index]
            var low = 0
            var high = tailIndices.count
            while low < high {
                let mid = (low + high) / 2
                if values[tailIndices[mid]] < candidate {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            if low > 0 {
                previous[index] = tailIndices[low - 1]
            }
            if low == tailIndices.count {
                tailIndices.append(index)
            } else {
                tailIndices[low] = index
            }
        }

        var result = Set<Int>()
        var cursor = tailIndices.last ?? -1
        while cursor >= 0 {
            result.insert(values[cursor])
            cursor = previous[cursor]
        }
        return result
    }
}
