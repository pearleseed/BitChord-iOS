import AudioDSPAtomics
import Foundation
import os

// Hand-off between whoever changes a setting (the main actor, a settings
// observer) and the audio thread that reads it.
//
// The audio thread must never wait, so nothing it touches here takes a lock:
// it reads a 64-bit word with a C11 atomic load, or swaps a triple-buffer index.
// Writers may take a lock among themselves (several settings observers can
// race each other), because the audio thread never contends for it.

/// A 64-bit word shared between a control thread and the audio thread.
///
/// SAFETY: All accesses delegate to C11 `<stdatomic.h>` operations on the heap-allocated cell.
public final class AtomicWord: @unchecked Sendable {
    private let cell: BitchordAtomicI64Ref

    public init(_ value: Int64 = 0) {
        cell = bitchord_atomic_i64_create(value)
    }

    deinit {
        bitchord_atomic_i64_destroy(cell)
    }

    @inline(__always)
    public func load() -> Int64 {
        bitchord_atomic_i64_load(cell)
    }

    @inline(__always)
    public func store(_ value: Int64) {
        bitchord_atomic_i64_store(cell, value)
    }

    /// Stores [value] and returns what it replaced.
    @inline(__always)
    @discardableResult
    public func exchange(_ value: Int64) -> Int64 {
        bitchord_atomic_i64_exchange(cell, value)
    }

    @inline(__always)
    @discardableResult
    public func compareExchange(expected: Int64, desired: Int64) -> Bool {
        bitchord_atomic_i64_cas(cell, expected, desired)
    }

    @inline(__always)
    @discardableResult
    public func fetchAdd(_ delta: Int64) -> Int64 {
        bitchord_atomic_i64_fetch_add(cell, delta)
    }
}

/// Two `Float`s published together, so a reader can never see one half of an update.
enum FloatPair {
    @inline(__always)
    static func pack(_ first: Float, _ second: Float) -> Int64 {
        Int64(bitPattern: UInt64(first.bitPattern) << 32 | UInt64(second.bitPattern))
    }

    @inline(__always)
    static func unpack(_ word: Int64) -> (Float, Float) {
        let bits = UInt64(bitPattern: word)
        return (
            Float(bitPattern: UInt32(truncatingIfNeeded: bits >> 32)),
            Float(bitPattern: UInt32(truncatingIfNeeded: bits))
        )
    }
}

/// A block of `Float`s handed from writers to one reader without the reader ever waiting.
///
/// A classic triple buffer: the reader owns one slot, the writers own another,
/// and the third sits between them. Publishing fills the writers' slot and
/// swaps it into the middle; acquiring swaps the middle out to the reader when
/// something new has arrived. Every slot is touched by one side at a time, so
/// there is no torn read and no data race, and the reader's cost is one atomic
/// load per block (plus one swap when a change is waiting).
///
/// SAFETY: Disjoint slot ownership enforced by atomic middle-slot exchange and writer-side lock.
final class FloatTripleBuffer: @unchecked Sendable {
    let count: Int

    private let slots: UnsafeMutablePointer<Float>

    /// Index of the middle slot in the low two bits; bit 2 set when it holds an unread update.
    private let middle: AtomicWord

    /// The reader's slot. Only ever touched by the reader.
    private let readerSlot: UnsafeMutablePointer<Int>

    /// The writers' slot, and the lock that serialises writers against each other.
    private let writerSlot = OSAllocatedUnfairLock(initialState: 2)

    private static var fresh: Int64 { 4 }

    init(initial values: [Float]) {
        let count = values.count
        let slots = UnsafeMutablePointer<Float>.allocate(capacity: count * 3)
        for slot in 0..<3 {
            (slots + slot * count).initialize(from: values, count: count)
        }
        self.count = count
        self.slots = slots
        middle = AtomicWord(1)
        readerSlot = .allocate(capacity: 1)
        readerSlot.initialize(to: 0)
    }

    deinit {
        slots.deallocate()
        readerSlot.deallocate()
    }

    /// Control side: [fill] writes the new values into the slot it is handed.
    func publish(_ fill: @Sendable (UnsafeMutablePointer<Float>) -> Void) {
        writerSlot.withLock { back in
            fill(slots + back * count)
            let previous = middle.exchange(Int64(back) | Self.fresh)
            back = Int(previous & 3)
        }
    }

    /// Audio side: the newest values, and whether they changed since the last call.
    ///
    /// The pointer stays valid, and unchanged, until the reader acquires again.
    @inline(__always)
    func acquire() -> (values: UnsafePointer<Float>, isNew: Bool) {
        guard middle.load() & Self.fresh != 0 else {
            return (UnsafePointer(slots + readerSlot.pointee * count), false)
        }
        let previous = middle.exchange(Int64(readerSlot.pointee))
        readerSlot.pointee = Int(previous & 3)
        return (UnsafePointer(slots + readerSlot.pointee * count), true)
    }
}

/// Wait-free single-producer / single-reader triple buffer for small `Sendable` value structs.
///
/// The producer (e.g. render thread) publishes without locks or allocations; the consumer
/// (e.g. main actor) reads without blocking or tearing.
///
/// SAFETY: Slots are strictly partitioned between writer (producer) and readers via atomic state;
/// reader access is serialized under `readerLock` on the non-real-time control side.
public final class ValueTripleBuffer<Value: Sendable>: @unchecked Sendable {
    private let slots: UnsafeMutablePointer<Value>
    private let middle = AtomicWord(1)
    private let writerSlot: UnsafeMutablePointer<Int>
    private let readerState = OSAllocatedUnfairLock(initialState: 0)
    private static var fresh: Int64 { 4 }

    public init(initial: Value) {
        slots = .allocate(capacity: 3)
        for index in 0..<3 {
            (slots + index).initialize(to: initial)
        }
        writerSlot = .allocate(capacity: 1)
        writerSlot.initialize(to: 2)
    }

    deinit {
        slots.deinitialize(count: 3)
        slots.deallocate()
        writerSlot.deallocate()
    }

    /// Producer side (wait-free, lock-free, allocation-free).
    @inline(__always)
    public func publish(_ value: Value) {
        let back = writerSlot.pointee
        slots[back] = value
        let previous = middle.exchange(Int64(back) | Self.fresh)
        writerSlot.pointee = Int(previous & 3)
    }

    /// Consumer side (non-real-time; never blocks the producer).
    public func acquire() -> Value {
        readerState.withLock { readerSlot in
            if middle.load() & Self.fresh != 0 {
                let previous = middle.exchange(Int64(readerSlot))
                readerSlot = Int(previous & 3)
            }
            return slots[readerSlot]
        }
    }
}
