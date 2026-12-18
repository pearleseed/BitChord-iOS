import Foundation
import Testing

@testable import AudioCache

@Suite("AudioCacheEvictor Binary Heap")
struct AudioCacheEvictorHeapTests {
    @Test
    func spanOrderHeapMaintainsOrderAcrossInsertUpdateAndArbitraryRemovals() {
        var order = SpanOrder()
        let spans = [
            AudioCacheSpan(key: AudioCacheKey(rawValue: "k2"), start: 0, length: 100, touched: 20),
            AudioCacheSpan(key: AudioCacheKey(rawValue: "k1"), start: 200, length: 100, touched: 10),
            AudioCacheSpan(key: AudioCacheKey(rawValue: "k1"), start: 0, length: 100, touched: 10),
            AudioCacheSpan(key: AudioCacheKey(rawValue: "k3"), start: 0, length: 100, touched: 15),
            AudioCacheSpan(key: AudioCacheKey(rawValue: "k0"), start: 0, length: 100, touched: 10)
        ]

        for span in spans {
            order.insert(span)
        }
        #expect(order.count == 5)
        #expect(order.contains(spans[3]))

        // Removing a middle element preserves heap order for remaining spans.
        let removedFirst = order.remove(spans[3])
        #expect(removedFirst)
        let removedAgain = order.remove(spans[3])
        #expect(!removedAgain)
        #expect(!order.contains(spans[3]))
        #expect(order.count == 4)

        var popped: [AudioCacheSpan] = []
        while let next = order.popFirst() {
            popped.append(next)
        }
        #expect(popped.count == 4)
        for index in 0..<(popped.count - 1) {
            #expect(SpanOrder.precedes(popped[index], popped[index + 1]))
        }
        #expect(order.isEmpty)
    }

    @Test
    func evictorProtectsHeadsWithinBudgetAndAppliesLoweredCeiling() {
        var evictor = AudioCacheEvictor(
            maxBytes: 1_000,
            headBytes: 100,
            headBudgetBytes: 300
        )

        // Add 200 tail spans plus 3 protected heads, staying bounded by eviction.
        for headIndex in 0..<3 {
            let head = AudioCacheSpan(
                key: AudioCacheKey(rawValue: "head-\(headIndex)"),
                start: 0,
                length: 100,
                touched: Int64(headIndex + 1)
            )
            let evicted = evictor.spanAdded(head)
            #expect(evicted.isEmpty)
            #expect(evictor.isProtected(head))
        }
        #expect(evictor.protectedSize == 300)

        for index in 0..<200 {
            let tail = AudioCacheSpan(
                key: AudioCacheKey(rawValue: "tail-\(index)"),
                start: 500,
                length: 100,
                touched: Int64(10 + index)
            )
            _ = evictor.startFile(length: tail.length)
            let evicted = evictor.spanAdded(tail)
            #expect(evicted.allSatisfy { !$0.key.rawValue.hasPrefix("head-") })
            #expect(evictor.currentSize <= 1_000)
        }

        // Shrinking ceiling below protected budget releases oldest protected heads to LRU.
        evictor.maxBytes = 200
        let reclaimed = evictor.applyNow()
        #expect(!reclaimed.isEmpty)
        #expect(evictor.currentSize <= 200)
        #expect(evictor.protectedSize >= 0)
        #expect(evictor.currentSize >= 0)
    }
}
